#include "native_hevc_decoder.h"

#include <d3d10_1.h>
#include <d3d11.h>
#include <dxgi1_2.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mftransform.h>
#include <wrl/client.h>

#include <algorithm>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <deque>
#include <iomanip>
#include <memory>
#include <mutex>
#include <sstream>
#include <thread>
#include <utility>

namespace psh {
// Dart calls this same clock via a leaf FFI call. No cross-host time offset.
extern "C" __declspec(dllexport) std::int64_t PunkTraceNowUs() {
  static const auto hz = [] {
    LARGE_INTEGER frequency;
    QueryPerformanceFrequency(&frequency);
    return frequency.QuadPart;
  }();
  LARGE_INTEGER ticks;
  QueryPerformanceCounter(&ticks);
  return ticks.QuadPart / hz * 1000000 + ticks.QuadPart % hz * 1000000 / hz;
}

namespace {

using Microsoft::WRL::ComPtr;
using Status = NativeHevcDecoder::Status;
using namespace std::chrono_literals;

constexpr std::size_t kMaxQueuedFrames = 4;

struct AccessUnit {
  std::vector<std::uint8_t> bytes;
  std::int64_t timestamp_us;
  bool key_frame;
  bool discontinuity;
  std::uint64_t generation;
  NativeHevcDecoder::Reply reply;
  std::int64_t sequence;
};

struct DecodeTiming {
  std::int64_t start = 0, end = 0, input = 0, drain = 0, convert = 0, wait = 0;
  std::int64_t outputs = 0, output_sequence = 0;
};

template <typename F>
auto Timed(std::int64_t* elapsed, F operation) {
  if (!elapsed) return operation();
  const auto start = PunkTraceNowUs();
  const auto result = operation();
  *elapsed += PunkTraceNowUs() - start;
  return result;
}

struct SharedTexture {
  std::int64_t sequence = 0;
  std::int64_t id = 0;
  ComPtr<ID3D11Texture2D> texture;
  FlutterDesktopGpuSurfaceDescriptor descriptor{};
};

std::string DescribeError(const char* stage, HRESULT result) {
  std::ostringstream message;
  message << stage << " (0x" << std::hex << std::setw(8) << std::setfill('0')
          << static_cast<std::uint32_t>(result) << ')';
  return message.str();
}

bool HasAnnexBStartCode(const std::vector<std::uint8_t>& bytes) {
  if (bytes.size() < 5 || bytes[0] != 0 || bytes[1] != 0) return false;
  std::size_t offset = 2;
  while (offset + 2 < bytes.size() && bytes[offset] == 0) ++offset;
  return offset + 2 < bytes.size() && bytes[offset] == 1;
}

class DxvaHevcDecoder {
 public:
  DxvaHevcDecoder(UINT width, UINT height, UINT fps)
      : width_(width), height_(height), fps_(fps) {}

  ~DxvaHevcDecoder() {
    if (decoder_) decoder_->ProcessMessage(MFT_MESSAGE_NOTIFY_END_STREAMING, 0);
    decoder_.Reset();
    manager_.Reset();
    if (mf_started_) MFShutdown();
    if (com_started_) CoUninitialize();
  }

  bool Initialize(IDXGIAdapter* adapter, std::string& error) {
    HRESULT hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    if (FAILED(hr)) return Fail(error, "Initialize decoder COM", hr);
    com_started_ = true;
    hr = MFStartup(MF_VERSION, MFSTARTUP_LITE);
    if (FAILED(hr)) return Fail(error, "Start Media Foundation", hr);
    mf_started_ = true;
    hr = D3D11CreateDevice(adapter, D3D_DRIVER_TYPE_UNKNOWN, nullptr,
                          D3D11_CREATE_DEVICE_VIDEO_SUPPORT |
                              D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                          nullptr, 0, D3D11_SDK_VERSION, &device_, nullptr,
                          &context_);
    if (FAILED(hr)) return Fail(error, "Create Flutter-adapter D3D11 device", hr);
    ComPtr<ID3D10Multithread> multithread;
    hr = context_.As(&multithread);
    if (FAILED(hr)) return Fail(error, "Enable shared D3D11 context protection", hr);
    multithread->SetMultithreadProtected(TRUE);
    hr = device_.As(&video_device_);
    if (SUCCEEDED(hr)) hr = context_.As(&video_context_);
    if (FAILED(hr)) return Fail(error, "Open D3D11 video device", hr);

    const D3D11_VIDEO_DECODER_DESC mode{
        D3D11_DECODER_PROFILE_HEVC_VLD_MAIN, width_, height_, DXGI_FORMAT_NV12};
    UINT configurations = 0;
    hr = video_device_->GetVideoDecoderConfigCount(&mode, &configurations);
    if (FAILED(hr) || configurations == 0) {
      return Fail(error, "No hardware HEVC Main configuration for this size",
                  FAILED(hr) ? hr : MF_E_UNSUPPORTED_D3D_TYPE);
    }

    UINT token = 0;
    hr = MFCreateDXGIDeviceManager(&token, &manager_);
    if (SUCCEEDED(hr)) hr = manager_->ResetDevice(device_.Get(), token);
    if (FAILED(hr)) return Fail(error, "Bind decoder to the D3D11 device", hr);

    hr = OpenTransform();
    if (FAILED(hr)) return Fail(error, "Configure D3D11 HEVC MFT", hr);
    hr = CreateVideoProcessor();
    if (FAILED(hr)) return Fail(error, "Configure NV12-to-BGRA video processor", hr);
    hr = device_.As(&dxgi_device_);
    if (FAILED(hr)) return Fail(error, "Open DXGI completion queue", hr);
    completed_event_.reset(CreateEventW(nullptr, FALSE, FALSE, nullptr));
    if (!completed_event_) {
      return Fail(error, "Create DXGI completion event",
                  HRESULT_FROM_WIN32(GetLastError()));
    }
    hr = decoder_->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
    if (SUCCEEDED(hr)) {
      hr = decoder_->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);
    }
    return SUCCEEDED(hr) || Fail(error, "Start HEVC decoding", hr);
  }

  bool Decode(const AccessUnit& unit, std::shared_ptr<SharedTexture>& ready,
              std::string& error, DecodeTiming* timing) {
    if (timing) {
      timing->start = PunkTraceNowUs();
      if (unit.discontinuity) timestamps_.clear();
      // Output may be delayed. Match the MFT sample PTS to its input, never
      // assume the current submission produced the returned texture.
      if (timestamps_.size() == 256) timestamps_.pop_front();
      timestamps_.emplace_back(unit.timestamp_us * 10, unit.sequence);
    }
    if (unit.discontinuity) {
      HRESULT hr = decoder_->ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
      if (SUCCEEDED(hr)) {
        hr = decoder_->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);
      }
      if (FAILED(hr)) return Fail(error, "Flush HEVC reference frames", hr);
    }

    ComPtr<IMFSample> input;
    HRESULT hr = MakeInput(unit, &input);
    if (FAILED(hr)) return Fail(error, "Prepare HEVC access unit", hr);
    ComPtr<IMFSample> latest;
    auto submit = [&] {
      return Timed(timing ? &timing->input : nullptr,
                   [&] { return decoder_->ProcessInput(0, input.Get(), 0); });
    };
    auto drain = [&] {
      return Timed(timing ? &timing->drain : nullptr,
                   [&] { return Drain(&latest, timing); });
    };
    hr = submit();
    if (hr == MF_E_NOTACCEPTING) {
      hr = drain();
      if (SUCCEEDED(hr)) hr = submit();
    }
    if (FAILED(hr)) return Fail(error, "Submit HEVC access unit", hr);
    hr = drain();
    if (FAILED(hr)) return Fail(error, "Read HEVC decoder output", hr);
    if (!latest) return true;
    hr = Timed(timing ? &timing->convert : nullptr,
               [&] { return ConvertTexture(latest.Get(), ready, timing); });
    return SUCCEEDED(hr) ||
           Fail(error, "Require a hardware-decoded NV12 texture and publish BGRA",
                hr);
  }

 private:
  static bool Fail(std::string& error, const char* stage, HRESULT hr) {
    error = DescribeError(stage, hr);
    return false;
  }

  HRESULT OpenTransform() {
    // Microsoft's D3D11-aware HEVC transform is synchronous even when using
    // DXVA. The hardware MFT enumeration category misses it on Windows.
    MFT_REGISTER_TYPE_INFO compressed{MFMediaType_Video, MFVideoFormat_HEVC};
    IMFActivate** entries = nullptr;
    UINT32 count = 0;
    HRESULT hr = MFTEnumEx(
        MFT_CATEGORY_VIDEO_DECODER,
        MFT_ENUM_FLAG_SYNCMFT | MFT_ENUM_FLAG_SORTANDFILTER, &compressed,
        nullptr, &entries, &count);
    if (FAILED(hr)) return hr;
    hr = MF_E_TOPO_CODEC_NOT_FOUND;
    for (UINT32 index = 0; index < count; ++index) {
      if (!decoder_) {
        ComPtr<IMFTransform> candidate;
        hr = entries[index]->ActivateObject(IID_PPV_ARGS(&candidate));
        if (SUCCEEDED(hr)) hr = ConfigureTransform(candidate.Get());
        if (SUCCEEDED(hr)) {
          decoder_ = std::move(candidate);
        } else {
          entries[index]->ShutdownObject();
        }
      }
      entries[index]->Release();
    }
    CoTaskMemFree(entries);
    return hr;
  }

  HRESULT ConfigureTransform(IMFTransform* transform) {
    ComPtr<IMFAttributes> attributes;
    HRESULT hr = transform->GetAttributes(&attributes);
    if (FAILED(hr)) return hr;
    UINT32 aware = FALSE;
    if (FAILED(attributes->GetUINT32(MF_SA_D3D11_AWARE, &aware)) || !aware) {
      return MF_E_UNSUPPORTED_D3D_TYPE;
    }
    attributes->SetUINT32(MF_LOW_LATENCY, TRUE);
    hr = transform->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER,
                                   reinterpret_cast<ULONG_PTR>(manager_.Get()));
    if (FAILED(hr)) return hr;
    ComPtr<IMFMediaType> input;
    hr = MFCreateMediaType(&input);
    if (SUCCEEDED(hr)) hr = input->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
    if (SUCCEEDED(hr)) hr = input->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_HEVC);
    if (SUCCEEDED(hr)) hr = MFSetAttributeSize(input.Get(), MF_MT_FRAME_SIZE, width_, height_);
    if (SUCCEEDED(hr)) hr = MFSetAttributeRatio(input.Get(), MF_MT_FRAME_RATE, fps_, 1);
    if (SUCCEEDED(hr)) {
      hr = input->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
    }
    if (SUCCEEDED(hr)) hr = transform->SetInputType(0, input.Get(), 0);
    return SUCCEEDED(hr) ? ConfigureNv12(transform) : hr;
  }

  // A decoder may expose padded NV12 storage with a smaller visible rectangle.
  bool MatchesDisplay(IMFMediaType* type, UINT width, UINT height) const {
    if (width == width_ && height == height_) return true;
    if (width < width_ || height < height_ || width - width_ >= 64 ||
        height - height_ >= 64) {
      return false;
    }
    MFVideoArea area{};
    for (const auto& attribute : {MF_MT_MINIMUM_DISPLAY_APERTURE,
                                  MF_MT_GEOMETRIC_APERTURE}) {
      UINT32 size = 0;
      if (SUCCEEDED(type->GetBlob(attribute, reinterpret_cast<UINT8*>(&area),
                                  sizeof(area), &size)) && size == sizeof(area)) {
        return !area.OffsetX.value && !area.OffsetX.fract &&
               !area.OffsetY.value && !area.OffsetY.fract &&
               area.Area.cx == static_cast<LONG>(width_) &&
               area.Area.cy == static_cast<LONG>(height_);
      }
    }
    return false;
  }

  HRESULT ConfigureNv12(IMFTransform* transform) {
    for (DWORD index = 0;; ++index) {
      ComPtr<IMFMediaType> available;
      HRESULT hr = transform->GetOutputAvailableType(0, index, &available);
      if (FAILED(hr)) return hr;
      GUID subtype{};
      if (FAILED(available->GetGUID(MF_MT_SUBTYPE, &subtype)) ||
          subtype != MFVideoFormat_NV12) {
        continue;
      }
      UINT32 width = 0, height = 0;
      hr = MFGetAttributeSize(available.Get(), MF_MT_FRAME_SIZE, &width, &height);
      if (SUCCEEDED(hr) && !MatchesDisplay(available.Get(), width, height)) {
        return MF_E_INVALIDMEDIATYPE;
      }
      UINT32 nominal_range = MFNominalRange_Unknown;
      available->GetUINT32(MF_MT_VIDEO_NOMINAL_RANGE, &nominal_range);
      hr = transform->SetOutputType(0, available.Get(), 0);
      if (FAILED(hr)) return hr;
      MFT_OUTPUT_STREAM_INFO output{};
      hr = transform->GetOutputStreamInfo(0, &output);
      if (FAILED(hr)) return hr;
      // The HEVC stream can specify a different range after a format change.
      input_range_ = nominal_range == MFNominalRange_0_255
                         ? D3D11_VIDEO_PROCESSOR_NOMINAL_RANGE_0_255
                         : D3D11_VIDEO_PROCESSOR_NOMINAL_RANGE_16_235;
      if (processor_) ApplyInputColorSpace();
      return (output.dwFlags & (MFT_OUTPUT_STREAM_PROVIDES_SAMPLES |
                                MFT_OUTPUT_STREAM_CAN_PROVIDE_SAMPLES))
                 ? S_OK
                 : MF_E_UNSUPPORTED_D3D_TYPE;
    }
  }

  HRESULT MakeInput(const AccessUnit& unit, IMFSample** sample) const {
    ComPtr<IMFMediaBuffer> buffer;
    const auto size = static_cast<DWORD>(unit.bytes.size());
    HRESULT hr = MFCreateMemoryBuffer(size, &buffer);
    if (FAILED(hr)) return hr;
    BYTE* bytes = nullptr;
    hr = buffer->Lock(&bytes, nullptr, nullptr);
    if (FAILED(hr)) return hr;
    std::memcpy(bytes, unit.bytes.data(), size);
    buffer->Unlock();
    hr = buffer->SetCurrentLength(size);
    ComPtr<IMFSample> input;
    if (SUCCEEDED(hr)) hr = MFCreateSample(&input);
    if (SUCCEEDED(hr)) hr = input->AddBuffer(buffer.Get());
    if (SUCCEEDED(hr)) hr = input->SetSampleTime(unit.timestamp_us * 10);
    if (SUCCEEDED(hr)) hr = input->SetSampleDuration(10000000LL / fps_);
    if (SUCCEEDED(hr) && unit.key_frame) {
      hr = input->SetUINT32(MFSampleExtension_CleanPoint, TRUE);
    }
    if (SUCCEEDED(hr) && unit.discontinuity) {
      hr = input->SetUINT32(MFSampleExtension_Discontinuity, TRUE);
    }
    if (SUCCEEDED(hr)) *sample = input.Detach();
    return hr;
  }

  HRESULT Drain(ComPtr<IMFSample>* latest, DecodeTiming* timing) {
    for (int iteration = 0; iteration < 16; ++iteration) {
      MFT_OUTPUT_DATA_BUFFER output{};
      DWORD status = 0;
      HRESULT hr = decoder_->ProcessOutput(0, 1, &output, &status);
      ComPtr<IMFCollection> events;
      events.Attach(output.pEvents);
      ComPtr<IMFSample> sample;
      sample.Attach(output.pSample);
      if (hr == MF_E_TRANSFORM_NEED_MORE_INPUT) return S_OK;
      if (hr == MF_E_TRANSFORM_STREAM_CHANGE) {
        hr = ConfigureNv12(decoder_.Get());
        if (FAILED(hr)) return hr;
        continue;
      }
      if (FAILED(hr)) return hr;
      if (sample && timing) {
        ++timing->outputs;
        timing->output_sequence = 0;
        LONGLONG pts;
        if (SUCCEEDED(sample->GetSampleTime(&pts))) {
          const auto it = std::find_if(timestamps_.begin(), timestamps_.end(),
              [pts](const auto& entry) { return entry.first == pts; });
          if (it != timestamps_.end()) {
            timing->output_sequence = it->second;
            timestamps_.erase(it);
          }
        }
      }
      if (sample) *latest = std::move(sample);
    }
    return E_UNEXPECTED;
  }

  HRESULT CreateVideoProcessor() {
    D3D11_VIDEO_PROCESSOR_CONTENT_DESC format{};
    format.InputFrameFormat = D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE;
    format.InputFrameRate = {fps_, 1};
    format.InputWidth = width_;
    format.InputHeight = height_;
    format.OutputFrameRate = {fps_, 1};
    format.OutputWidth = width_;
    format.OutputHeight = height_;
    format.Usage = D3D11_VIDEO_USAGE_OPTIMAL_SPEED;
    HRESULT hr = video_device_->CreateVideoProcessorEnumerator(&format, &enumerator_);
    if (FAILED(hr)) return hr;
    UINT input_flags = 0, output_flags = 0;
    hr = enumerator_->CheckVideoProcessorFormat(DXGI_FORMAT_NV12, &input_flags);
    if (SUCCEEDED(hr)) {
      hr = enumerator_->CheckVideoProcessorFormat(DXGI_FORMAT_B8G8R8A8_UNORM,
                                                  &output_flags);
    }
    if (FAILED(hr)) return hr;
    if (!(input_flags & D3D11_VIDEO_PROCESSOR_FORMAT_SUPPORT_INPUT) ||
        !(output_flags & D3D11_VIDEO_PROCESSOR_FORMAT_SUPPORT_OUTPUT)) {
      return MF_E_UNSUPPORTED_D3D_TYPE;
    }
    hr = video_device_->CreateVideoProcessor(enumerator_.Get(), 0, &processor_);
    if (FAILED(hr)) return hr;
    const RECT visible{0, 0, static_cast<LONG>(width_), static_cast<LONG>(height_)};
    video_context_->VideoProcessorSetStreamSourceRect(processor_.Get(), 0, TRUE, &visible);
    video_context_->VideoProcessorSetStreamDestRect(processor_.Get(), 0, TRUE, &visible);
    video_context_->VideoProcessorSetOutputTargetRect(processor_.Get(), TRUE, &visible);
    video_context_->VideoProcessorSetStreamAutoProcessingMode(processor_.Get(), 0, FALSE);
    ApplyInputColorSpace();
    D3D11_VIDEO_PROCESSOR_COLOR_SPACE output_color{};
    video_context_->VideoProcessorSetOutputColorSpace(processor_.Get(), &output_color);
    return S_OK;
  }

  void ApplyInputColorSpace() {
    D3D11_VIDEO_PROCESSOR_COLOR_SPACE input_color{};
    input_color.YCbCr_Matrix = 1;  // BT.709.
    input_color.Nominal_Range = input_range_;
    video_context_->VideoProcessorSetStreamColorSpace(processor_.Get(), 0, &input_color);
  }

  HRESULT ConvertTexture(IMFSample* frame, std::shared_ptr<SharedTexture>& ready,
                         DecodeTiming* timing) {
    ComPtr<IMFMediaBuffer> buffer;
    ComPtr<IMFDXGIBuffer> dxgi;
    ComPtr<ID3D11Texture2D> source;
    HRESULT hr = frame->GetBufferByIndex(0, &buffer);
    if (SUCCEEDED(hr)) hr = buffer.As(&dxgi);
    if (SUCCEEDED(hr)) hr = dxgi->GetResource(IID_PPV_ARGS(&source));
    UINT subresource = 0;
    if (SUCCEEDED(hr)) hr = dxgi->GetSubresourceIndex(&subresource);
    if (FAILED(hr)) return hr;
    D3D11_TEXTURE2D_DESC source_desc{};
    source->GetDesc(&source_desc);
    ComPtr<ID3D11Device> source_device;
    source->GetDevice(&source_device);
    if (source_device.Get() != device_.Get() || source_desc.Format != DXGI_FORMAT_NV12 ||
        !(source_desc.BindFlags & D3D11_BIND_DECODER) || source_desc.Width < width_ ||
        source_desc.Height < height_ || source_desc.MipLevels == 0 ||
        subresource / source_desc.MipLevels >= source_desc.ArraySize) {
      return MF_E_UNSUPPORTED_D3D_TYPE;
    }
    D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC input_desc{};
    input_desc.ViewDimension = D3D11_VPIV_DIMENSION_TEXTURE2D;
    input_desc.Texture2D.MipSlice = subresource % source_desc.MipLevels;
    input_desc.Texture2D.ArraySlice = subresource / source_desc.MipLevels;
    ComPtr<ID3D11VideoProcessorInputView> input;
    hr = video_device_->CreateVideoProcessorInputView(
        source.Get(), enumerator_.Get(), &input_desc, &input);
    if (FAILED(hr)) return hr;

    auto surface = std::make_shared<SharedTexture>();
    D3D11_TEXTURE2D_DESC output_desc{};
    output_desc.Width = width_;
    output_desc.Height = height_;
    output_desc.MipLevels = 1;
    output_desc.ArraySize = 1;
    output_desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    output_desc.SampleDesc.Count = 1;
    output_desc.Usage = D3D11_USAGE_DEFAULT;
    output_desc.BindFlags = D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE;
    output_desc.MiscFlags = D3D11_RESOURCE_MISC_SHARED;
    hr = device_->CreateTexture2D(&output_desc, nullptr, &surface->texture);
    if (FAILED(hr)) return hr;
    D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC view_desc{};
    view_desc.ViewDimension = D3D11_VPOV_DIMENSION_TEXTURE2D;
    ComPtr<ID3D11VideoProcessorOutputView> output;
    hr = video_device_->CreateVideoProcessorOutputView(
        surface->texture.Get(), enumerator_.Get(), &view_desc, &output);
    if (FAILED(hr)) return hr;
    ComPtr<IDXGIResource> resource;
    HANDLE handle = nullptr;
    hr = surface->texture.As(&resource);
    if (SUCCEEDED(hr)) hr = resource->GetSharedHandle(&handle);
    if (FAILED(hr) || handle == nullptr) return FAILED(hr) ? hr : E_FAIL;

    D3D11_VIDEO_PROCESSOR_STREAM stream{};
    stream.Enable = TRUE;
    stream.pInputSurface = input.Get();
    hr = video_context_->VideoProcessorBlt(processor_.Get(), output.Get(), 0, 1, &stream);
    if (FAILED(hr)) return hr;
    // The D3D11 event query can complete before the video processor's writes
    // are visible to the device importing the shared texture.
    hr = dxgi_device_->EnqueueSetEvent(completed_event_.get());
    if (FAILED(hr)) return hr;
    const DWORD waited = Timed(timing ? &timing->wait : nullptr, [&] {
      return WaitForSingleObject(completed_event_.get(), 100);
    });
    if (waited == WAIT_TIMEOUT) return HRESULT_FROM_WIN32(ERROR_TIMEOUT);
    if (waited != WAIT_OBJECT_0) {
      return waited == WAIT_FAILED ? HRESULT_FROM_WIN32(GetLastError())
                                   : E_UNEXPECTED;
    }
    hr = device_->GetDeviceRemovedReason();
    if (FAILED(hr)) return hr;
    surface->descriptor = {sizeof(surface->descriptor), handle, width_, height_,
                           width_, height_, kFlutterDesktopPixelFormatBGRA8888,
                           nullptr, nullptr};
    ready = std::move(surface);
    return S_OK;
  }

  std::deque<std::pair<std::int64_t, std::int64_t>> timestamps_;
  const UINT width_, height_, fps_;
  D3D11_VIDEO_PROCESSOR_NOMINAL_RANGE input_range_ =
      D3D11_VIDEO_PROCESSOR_NOMINAL_RANGE_16_235;
  bool com_started_ = false;
  bool mf_started_ = false;
  std::unique_ptr<void, decltype(&CloseHandle)> completed_event_{nullptr,
                                                               &CloseHandle};
  ComPtr<ID3D11Device> device_;
  ComPtr<IDXGIDevice2> dxgi_device_;
  ComPtr<ID3D11DeviceContext> context_;
  ComPtr<ID3D11VideoDevice> video_device_;
  ComPtr<ID3D11VideoContext> video_context_;
  ComPtr<IMFDXGIDeviceManager> manager_;
  ComPtr<IMFTransform> decoder_;
  ComPtr<ID3D11VideoProcessorEnumerator> enumerator_;
  ComPtr<ID3D11VideoProcessor> processor_;
};

}  // namespace

class NativeHevcDecoder::State {
 public:
  State(IDXGIAdapter* adapter, UINT width, UINT height, UINT fps)
      : worker_([this, adapter = ComPtr<IDXGIAdapter>(adapter), width, height, fps] {
          Run(adapter.Get(), width, height, fps);
        }) {}

  ~State() { Close(); }

  bool WaitUntilInitialized(std::string& error) {
    std::unique_lock<std::mutex> lock(mutex_);
    changed_.wait(lock, [this] { return initialized_; });
    error = error_;
    return error.empty();
  }

  void SetFrameAvailable(std::function<void()> callback) {
    std::lock_guard<std::mutex> lock(mutex_);
    frame_available_ = std::move(callback);
  }

  void Push(const std::vector<std::uint8_t>& bytes, std::int64_t timestamp_us,
            bool key_frame, Reply reply, std::int64_t sequence) {
    if (bytes.size() > kMaxAccessUnitBytes || !HasAnnexBStartCode(bytes) ||
        timestamp_us < 0 || timestamp_us > INT64_MAX / 10) {
      return reply(Status::kFailed, "Invalid Annex B HEVC access unit or timestamp");
    }
    Status result = Status::kBuffered;
    std::string error;
    std::deque<AccessUnit> dropped;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      if (!error_.empty()) {
        result = Status::kFailed;
        error = error_;
      } else if (closed_) {
        result = Status::kClosed;
      } else if (pending_.size() == kMaxQueuedFrames) {
        result = Status::kBusy;
        ++generation_;
        need_key_frame_ = true;
        dropped.swap(pending_);
      } else if (need_key_frame_ && !key_frame) {
        result = Status::kNeedKeyFrame;
      } else {
        pending_.push_back(
            {bytes, timestamp_us, key_frame, need_key_frame_, generation_,
             std::move(reply), sequence});
        need_key_frame_ = false;
      }
    }
    for (auto& unit : dropped) unit.reply(Status::kNeedKeyFrame, {});
    if (result == Status::kBuffered) {
      changed_.notify_one();
    } else {
      reply(result, error);
    }
  }

  std::vector<std::int64_t> TakeTrace() {
    std::vector<std::int64_t> batch;
    batch.reserve(8192);
    std::lock_guard<std::mutex> lock(mutex_);
    batch.swap(trace_);
    batch.push_back(lost_);
    lost_ = 0;
    return batch;
  }

  const FlutterDesktopGpuSurfaceDescriptor* ReadTexture() {
    std::lock_guard<std::mutex> lock(mutex_);
    if (tracing_) {
      Record({2, PunkTraceNowUs(), latest_ ? latest_->id : 0,
              latest_ ? latest_->sequence : 0, latest_ && latest_ != raster_ ? 1 : 0});
    }
    // The raster thread retains the descriptor and texture while Flutter
    // imports the shared handle. The decoder may publish the next one sooner.
    raster_ = latest_;
    notification_pending_ = false;
    if (waiting_for_read_) changed_.notify_one();
    return raster_ ? &raster_->descriptor : nullptr;
  }

  void Close() {
    std::deque<AccessUnit> canceled;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      closed_ = true;
      canceled.swap(pending_);
    }
    changed_.notify_one();
    for (auto& unit : canceled) unit.reply(Status::kClosed, {});
    if (worker_.joinable()) worker_.join();
  }

 private:
  // Packed records, drained by the stats poll. Never serialize or write files
  // on the raster or decoder thread.
  void Record(std::initializer_list<std::int64_t> fields) {
    if (trace_.size() >= 65536) {
      ++lost_;
      return;
    }
    trace_.insert(trace_.end(), fields);
  }

  void Run(IDXGIAdapter* adapter, UINT width, UINT height, UINT fps) {
    DxvaHevcDecoder decoder(width, height, fps);
    std::string error;
    const bool ready = decoder.Initialize(adapter, error);
    {
      std::lock_guard<std::mutex> lock(mutex_);
      initialized_ = true;
      error_ = error;
    }
    changed_.notify_one();
    if (!ready) return;

    for (;;) {
      AccessUnit unit;
      {
        std::unique_lock<std::mutex> lock(mutex_);
        changed_.wait(lock, [this] { return closed_ || !pending_.empty(); });
        if (closed_) return;
        unit = std::move(pending_.front());
        pending_.pop_front();
      }
      std::shared_ptr<SharedTexture> texture;
      DecodeTiming timing;
      const bool decoded = decoder.Decode(unit, texture, error,
                                          unit.sequence ? &timing : nullptr);
      if (unit.sequence) timing.end = PunkTraceNowUs();
      if (!decoded) {
        std::deque<AccessUnit> failed;
        {
          std::lock_guard<std::mutex> lock(mutex_);
          error_ = error;
          if (unit.sequence) RecordDecode(unit, timing, 0);
          failed.swap(pending_);
        }
        unit.reply(Status::kFailed, error);
        for (auto& waiting : failed) waiting.reply(Status::kFailed, error);
        return;
      }
      std::function<void()> notify;
      Status status = Status::kBuffered;
      {
        std::unique_lock<std::mutex> lock(mutex_);
        if (texture && fps >= 90 && notification_pending_ && !closed_) {
          // Give the raster thread a bounded chance to consume the previous
          // frame. Stop waiting on close or if Flutter has stopped painting.
          waiting_for_read_ = true;
          changed_.wait_for(lock, 5ms, [this] {
            return closed_ || !notification_pending_;
          });
          waiting_for_read_ = false;
        }
        if (closed_) {
          status = Status::kClosed;
        } else if (unit.generation != generation_) {
          status = Status::kNeedKeyFrame;
        } else if (texture) {
          if (unit.sequence) {
            tracing_ = true;
            texture->sequence = timing.output_sequence;
            texture->id = ++texture_id_;
          }
          latest_ = std::move(texture);
          status = Status::kReady;
          if (!notification_pending_) {
            notification_pending_ = true;
            notify = frame_available_;
          }
        }
        if (unit.sequence) {
          RecordDecode(unit, timing, status == Status::kReady ? texture_id_ : 0);
        }
      }
      if (notify) notify();
      unit.reply(status, {});
    }
  }

  void RecordDecode(const AccessUnit& unit, const DecodeTiming& t, std::int64_t id) {
    Record({1, unit.sequence, t.start, t.end, t.input, t.drain, t.convert,
            t.wait, t.outputs, t.output_sequence, id});
  }

  bool tracing_ = false;
  std::int64_t texture_id_ = 0, lost_ = 0;
  std::vector<std::int64_t> trace_;
  std::mutex mutex_;
  std::condition_variable changed_;
  bool initialized_ = false;
  bool closed_ = false;
  bool need_key_frame_ = true;
  bool notification_pending_ = false;
  bool waiting_for_read_ = false;
  std::uint64_t generation_ = 0;
  std::string error_;
  std::deque<AccessUnit> pending_;
  std::shared_ptr<SharedTexture> latest_;
  std::shared_ptr<SharedTexture> raster_;
  std::function<void()> frame_available_;
  std::thread worker_;
};

std::unique_ptr<NativeHevcDecoder> NativeHevcDecoder::Create(
    IDXGIAdapter* adapter, std::uint32_t width, std::uint32_t height,
    std::uint32_t fps, std::string& error) {
  if (adapter == nullptr) {
    error = "Flutter did not supply a DXGI graphics adapter";
    return nullptr;
  }
  auto state = std::make_unique<State>(adapter, width, height, fps);
  if (!state->WaitUntilInitialized(error)) return nullptr;
  return std::unique_ptr<NativeHevcDecoder>(new NativeHevcDecoder(std::move(state)));
}

NativeHevcDecoder::NativeHevcDecoder(std::unique_ptr<State> state)
    : state_(std::move(state)) {}

NativeHevcDecoder::~NativeHevcDecoder() = default;

void NativeHevcDecoder::SetFrameAvailable(std::function<void()> callback) {
  state_->SetFrameAvailable(std::move(callback));
}

void NativeHevcDecoder::Push(const std::vector<std::uint8_t>& bytes,
                             std::int64_t timestamp_us, bool key_frame, Reply reply,
                             std::int64_t trace_sequence) {
  state_->Push(bytes, timestamp_us, key_frame, std::move(reply), trace_sequence);
}

std::vector<std::int64_t> NativeHevcDecoder::TakeTrace() {
  return state_->TakeTrace();
}

const FlutterDesktopGpuSurfaceDescriptor* NativeHevcDecoder::ReadTexture() {
  return state_->ReadTexture();
}

void NativeHevcDecoder::Close() { state_->Close(); }

}  // namespace psh
