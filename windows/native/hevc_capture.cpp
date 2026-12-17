#include "hevc_capture.h"

#include <d3d10_1.h>
#include <d3d11.h>
#include <dxgi1_2.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mftransform.h>
#include <strmif.h>
#include <codecapi.h>
#include <wrl/client.h>

#include <chrono>
#include <cstdio>
#include <cwchar>

namespace psh {

std::int64_t CaptureClockUs() {
  return std::chrono::duration_cast<std::chrono::microseconds>(
             std::chrono::steady_clock::now().time_since_epoch())
      .count();
}

namespace {

using Microsoft::WRL::ComPtr;

#define CHECK_HR(call)                                                        \
  do {                                                                        \
    const HRESULT status_code = (call);                                       \
    if (FAILED(status_code)) {                                                \
      std::fprintf(stderr, "HEVC capture %d failed (%08lX)\n", __LINE__,      \
                   static_cast<unsigned long>(status_code));                  \
      return false;                                                           \
    }                                                                         \
  } while (false)

struct Activations {
  IMFActivate** items = nullptr;
  UINT32 count = 0;
  ~Activations() {
    for (UINT32 i = 0; i < count; ++i) items[i]->Release();
    CoTaskMemFree(items);
  }
};

class Capture {
 public:
  explicit Capture(const CaptureProfile& profile) : profile_(profile) {}

  ~Capture() {
    if (encoder_) encoder_->ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
    if (activation_) activation_->ShutdownObject();
    if (timer_) CloseHandle(timer_);
  }

  bool Open(bool probe) {
    ComPtr<IDXGIFactory1> factory;
    CHECK_HR(CreateDXGIFactory1(IID_PPV_ARGS(&factory)));
    const auto monitor =
        MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY);
    for (UINT i = 0;; ++i) {
      ComPtr<IDXGIAdapter1> adapter;
      CHECK_HR(factory->EnumAdapters1(i, &adapter));
      for (UINT j = 0;; ++j) {
        ComPtr<IDXGIOutput> output;
        if (FAILED(adapter->EnumOutputs(j, &output))) break;
        DXGI_OUTPUT_DESC desc{};
        CHECK_HR(output->GetDesc(&desc));
        if (!desc.AttachedToDesktop || desc.Monitor != monitor) continue;
        if (desc.Rotation != DXGI_MODE_ROTATION_IDENTITY) return false;
        if (!probe) {
          DISPLAY_DEVICEW display{};
          display.cb = sizeof(display);
          DWORD index = 0;
          while (EnumDisplayDevicesW(nullptr, index, &display, 0)) {
            if (std::wcscmp(display.DeviceName, desc.DeviceName) == 0) break;
            ++index;
          }
          if (std::to_string(index) != profile_.source ||
              !(display.StateFlags & DISPLAY_DEVICE_PRIMARY_DEVICE) ||
              std::wcscmp(display.DeviceName, desc.DeviceName) != 0) {
            return false;
          }
        }
        return Configure(adapter.Get(), output.Get(), desc, probe);
      }
    }
  }

  bool Run(bool probe, const std::atomic<bool>& stop,
           std::atomic<bool>& key_frame,
           const std::function<void(EncodedFrame)>& emit) {
    const auto interval = (1000000 + profile_.fps - 1) / profile_.fps;
    auto next = CaptureClockUs();
    auto last_output = next;
    unsigned requests = 0;
    while (!stop.load()) {
      const auto now = CaptureClockUs();
      if (now - last_output > 2000000) return false;
      ComPtr<IMFMediaEvent> event;
      const auto hr = events_->GetEvent(MF_EVENT_FLAG_NO_WAIT, &event);
      if (hr != MF_E_NO_EVENTS_AVAILABLE) {
        CHECK_HR(hr);
        MediaEventType type;
        HRESULT status;
        CHECK_HR(event->GetType(&type));
        CHECK_HR(event->GetStatus(&status));
        CHECK_HR(status);
        if (type == MEError) return false;
        if (type == METransformNeedInput) ++requests;
        if (type == METransformHaveOutput) {
          EncodedFrame frame;
          if (!Receive(frame)) return false;
          if (probe) return frame.key_frame && !headers_.empty();
          emit(std::move(frame));
          last_output = now;
        }
        continue;
      }
      if (!requests || now < next) {
        LARGE_INTEGER delay{};
        delay.QuadPart = -5000;
        if (timer_ && SetWaitableTimer(timer_, &delay, 0, nullptr, nullptr, FALSE)) {
          WaitForSingleObject(timer_, 5);
        } else {
          Sleep(1);
        }
        continue;
      }
      if (!probe) {
        bool updated = false;
        if (!UpdateDesktop(updated)) return false;
        // Avoid repeatedly encoding a static desktop. Keep occasional refresh
        // frames so the hardware encoder can drain and the viewer stays live.
        if (!updated && (!have_frame_ ||
                         (!key_frame.load() && now - last_output < 500000))) {
          continue;
        }
      }
      if (key_frame.exchange(false)) {
        SetOption(CODECAPI_AVEncVideoForceKeyFrame, 1);
      }
      if (!Submit()) return false;
      --requests;
      next = (now - next >= interval ? now : next) + interval;
    }
    return !probe;
  }

 private:
  bool Configure(IDXGIAdapter1* adapter, IDXGIOutput* output,
                 const DXGI_OUTPUT_DESC& desc, bool probe) {
    timer_ = CreateWaitableTimerExW(nullptr, nullptr,
                                    CREATE_WAITABLE_TIMER_HIGH_RESOLUTION,
                                    TIMER_ALL_ACCESS);
    CHECK_HR(D3D11CreateDevice(adapter, D3D_DRIVER_TYPE_UNKNOWN, nullptr,
                              D3D11_CREATE_DEVICE_VIDEO_SUPPORT |
                                  D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                              nullptr, 0, D3D11_SDK_VERSION, &device_, nullptr,
                              &context_));
    ComPtr<ID3D10Multithread> multithread;
    CHECK_HR(context_.As(&multithread));
    multithread->SetMultithreadProtected(TRUE);
    ComPtr<IDXGIOutput1> primary;
    CHECK_HR(output->QueryInterface(IID_PPV_ARGS(&primary)));
    if (!probe) CHECK_HR(primary->DuplicateOutput(device_.Get(), &desktop_));
    const auto& bounds = desc.DesktopCoordinates;
    width_ = bounds.right - bounds.left;
    height_ = bounds.bottom - bounds.top;
    if (!PrepareConverter()) return false;
    DXGI_ADAPTER_DESC1 gpu{};
    CHECK_HR(adapter->GetDesc1(&gpu));
    return PrepareEncoder(gpu.AdapterLuid);
  }

  bool PrepareConverter() {
    CHECK_HR(device_.As(&video_));
    CHECK_HR(context_.As(&processor_context_));
    D3D11_VIDEO_PROCESSOR_CONTENT_DESC desc{};
    desc.InputFrameFormat = D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE;
    desc.InputWidth = width_;
    desc.InputHeight = height_;
    desc.OutputWidth = profile_.width;
    desc.OutputHeight = profile_.height;
    desc.InputFrameRate = desc.OutputFrameRate = {profile_.fps, 1};
    desc.Usage = D3D11_VIDEO_USAGE_OPTIMAL_SPEED;
    CHECK_HR(video_->CreateVideoProcessorEnumerator(&desc, &formats_));
    CHECK_HR(video_->CreateVideoProcessor(formats_.Get(), 0, &processor_));
    D3D11_TEXTURE2D_DESC texture{};
    texture.Width = width_;
    texture.Height = height_;
    texture.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    texture.ArraySize = texture.MipLevels = texture.SampleDesc.Count = 1;
    texture.BindFlags = D3D11_BIND_RENDER_TARGET;
    CHECK_HR(device_->CreateTexture2D(&texture, nullptr, &source_));
    ComPtr<ID3D11RenderTargetView> target;
    CHECK_HR(device_->CreateRenderTargetView(source_.Get(), nullptr, &target));
    constexpr float black[] = {0, 0, 0, 1};
    context_->ClearRenderTargetView(target.Get(), black);
    D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC input{};
    input.ViewDimension = D3D11_VPIV_DIMENSION_TEXTURE2D;
    CHECK_HR(video_->CreateVideoProcessorInputView(
        source_.Get(), formats_.Get(), &input, &input_));
    D3D11_VIDEO_PROCESSOR_COLOR_SPACE rgb{};
    rgb.Nominal_Range = D3D11_VIDEO_PROCESSOR_NOMINAL_RANGE_0_255;
    processor_context_->VideoProcessorSetStreamColorSpace(processor_.Get(), 0, &rgb);
    D3D11_VIDEO_PROCESSOR_COLOR_SPACE yuv{};
    yuv.YCbCr_Matrix = 1;
    yuv.Nominal_Range = D3D11_VIDEO_PROCESSOR_NOMINAL_RANGE_16_235;
    processor_context_->VideoProcessorSetOutputColorSpace(processor_.Get(), &yuv);
    return true;
  }

  bool PrepareEncoder(LUID luid) {
    UINT token;
    CHECK_HR(MFCreateDXGIDeviceManager(&token, &manager_));
    CHECK_HR(manager_->ResetDevice(device_.Get(), token));
    ComPtr<IMFAttributes> filter;
    CHECK_HR(MFCreateAttributes(&filter, 1));
    CHECK_HR(filter->SetBlob(MFT_ENUM_ADAPTER_LUID,
                             reinterpret_cast<const BYTE*>(&luid), sizeof(luid)));
    MFT_REGISTER_TYPE_INFO input{MFMediaType_Video, MFVideoFormat_NV12};
    MFT_REGISTER_TYPE_INFO output{MFMediaType_Video, MFVideoFormat_HEVC};
    Activations candidates;
    CHECK_HR(MFTEnum2(MFT_CATEGORY_VIDEO_ENCODER,
                      MFT_ENUM_FLAG_HARDWARE | MFT_ENUM_FLAG_SORTANDFILTER,
                      &input, &output, filter.Get(), &candidates.items,
                      &candidates.count));
    for (UINT i = 0; i < candidates.count; ++i) {
      activation_ = candidates.items[i];
      if (ConfigureEncoder()) return true;
      activation_->ShutdownObject();
      activation_.Reset();
      encoder_.Reset();
      codec_.Reset();
      events_.Reset();
    }
    return false;
  }

  void SetOption(const GUID& option, ULONG value, bool boolean = false) {
    VARIANT parameter{};
    parameter.vt = static_cast<VARTYPE>(boolean ? VT_BOOL : VT_UI4);
    if (boolean) {
      parameter.boolVal = value ? VARIANT_TRUE : VARIANT_FALSE;
    } else {
      parameter.ulVal = value;
    }
    codec_->SetValue(&option, &parameter);
  }

  bool ConfigureEncoder() {
    CHECK_HR(activation_->ActivateObject(IID_PPV_ARGS(&encoder_)));
    ComPtr<IMFAttributes> attrs;
    CHECK_HR(encoder_->GetAttributes(&attrs));
    CHECK_HR(attrs->SetUINT32(MF_TRANSFORM_ASYNC_UNLOCK, TRUE));
    attrs->SetUINT32(MF_LOW_LATENCY, TRUE);
    CHECK_HR(encoder_.As(&events_));
    CHECK_HR(encoder_.As(&codec_));
    CHECK_HR(encoder_->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER,
                                      reinterpret_cast<ULONG_PTR>(manager_.Get())));
    SetOption(CODECAPI_AVLowLatencyMode, 1, true);
    SetOption(CODECAPI_AVEncMPVDefaultBPictureCount, 0);
    SetOption(CODECAPI_AVEncMPVGOPSize, profile_.fps);
    SetOption(CODECAPI_AVEncCommonRateControlMode, eAVEncCommonRateControlMode_CBR);
    for (const bool output : {true, false}) {
      ComPtr<IMFMediaType> type;
      CHECK_HR(MFCreateMediaType(&type));
      CHECK_HR(type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video));
      CHECK_HR(type->SetGUID(MF_MT_SUBTYPE,
                             output ? MFVideoFormat_HEVC : MFVideoFormat_NV12));
      CHECK_HR(MFSetAttributeSize(type.Get(), MF_MT_FRAME_SIZE, profile_.width,
                                  profile_.height));
      CHECK_HR(MFSetAttributeRatio(type.Get(), MF_MT_FRAME_RATE, profile_.fps, 1));
      CHECK_HR(MFSetAttributeRatio(type.Get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1));
      CHECK_HR(type->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive));
      if (output) {
        CHECK_HR(type->SetUINT32(MF_MT_AVG_BITRATE, profile_.bitrate));
        CHECK_HR(type->SetUINT32(MF_MT_MPEG2_PROFILE, eAVEncH265VProfile_Main_420_8));
        CHECK_HR(encoder_->SetOutputType(0, type.Get(), 0));
      } else {
        CHECK_HR(encoder_->SetInputType(0, type.Get(), 0));
      }
    }
    CHECK_HR(encoder_->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0));
    CHECK_HR(encoder_->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0));
    return true;
  }

  bool UpdateDesktop(bool& updated) {
    ComPtr<IDXGIResource> image;
    DXGI_OUTDUPL_FRAME_INFO info{};
    const auto hr = desktop_->AcquireNextFrame(have_frame_ ? 1 : 10, &info, &image);
    if (hr == DXGI_ERROR_WAIT_TIMEOUT) return true;
    CHECK_HR(hr);
    ComPtr<ID3D11Texture2D> frame;
    const auto result = image.As(&frame);
    if (SUCCEEDED(result)) context_->CopyResource(source_.Get(), frame.Get());
    CHECK_HR(desktop_->ReleaseFrame());
    CHECK_HR(result);
    have_frame_ = true;
    updated = true;
    return true;
  }

  bool Submit() {
    const auto timestamp = CaptureClockUs();
    D3D11_TEXTURE2D_DESC desc{};
    desc.Width = profile_.width;
    desc.Height = profile_.height;
    desc.Format = DXGI_FORMAT_NV12;
    desc.ArraySize = desc.MipLevels = desc.SampleDesc.Count = 1;
    desc.BindFlags = D3D11_BIND_RENDER_TARGET;
    ComPtr<ID3D11Texture2D> texture;
    CHECK_HR(device_->CreateTexture2D(&desc, nullptr, &texture));
    D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC view{};
    view.ViewDimension = D3D11_VPOV_DIMENSION_TEXTURE2D;
    ComPtr<ID3D11VideoProcessorOutputView> output;
    CHECK_HR(video_->CreateVideoProcessorOutputView(
        texture.Get(), formats_.Get(), &view, &output));
    D3D11_VIDEO_PROCESSOR_STREAM stream{};
    stream.Enable = TRUE;
    stream.pInputSurface = input_.Get();
    CHECK_HR(processor_context_->VideoProcessorBlt(processor_.Get(), output.Get(),
                                                 0, 1, &stream));
    ComPtr<IMFMediaBuffer> buffer;
    CHECK_HR(MFCreateDXGISurfaceBuffer(__uuidof(ID3D11Texture2D), texture.Get(),
                                       0, FALSE, &buffer));
    ComPtr<IMFSample> sample;
    CHECK_HR(MFCreateSample(&sample));
    CHECK_HR(sample->AddBuffer(buffer.Get()));
    CHECK_HR(sample->SetSampleTime(timestamp * 10));
    CHECK_HR(sample->SetSampleDuration(10000000 / profile_.fps));
    CHECK_HR(encoder_->ProcessInput(0, sample.Get(), 0));
    return true;
  }

  bool Receive(EncodedFrame& frame) {
    MFT_OUTPUT_STREAM_INFO info{};
    CHECK_HR(encoder_->GetOutputStreamInfo(0, &info));
    MFT_OUTPUT_DATA_BUFFER output{};
    ComPtr<IMFSample> sample;
    if (!(info.dwFlags & MFT_OUTPUT_STREAM_PROVIDES_SAMPLES)) {
      ComPtr<IMFMediaBuffer> buffer;
      CHECK_HR(MFCreateAlignedMemoryBuffer(info.cbSize, info.cbAlignment, &buffer));
      CHECK_HR(MFCreateSample(&sample));
      CHECK_HR(sample->AddBuffer(buffer.Get()));
      output.pSample = sample.Get();
    }
    DWORD status;
    const auto hr = encoder_->ProcessOutput(0, 1, &output, &status);
    if (output.pEvents) output.pEvents->Release();
    if (!sample) sample.Attach(output.pSample);
    CHECK_HR(hr);
    if (!sample) return false;
    LONGLONG pts;
    CHECK_HR(sample->GetSampleTime(&pts));
    frame.timestamp_us = pts / 10;
    ComPtr<IMFMediaBuffer> buffer;
    CHECK_HR(sample->ConvertToContiguousBuffer(&buffer));
    BYTE* data = nullptr;
    DWORD length = 0;
    CHECK_HR(buffer->Lock(&data, nullptr, &length));
    if (length > 0 && length <= 8 * 1024 * 1024) {
      frame.bytes.assign(data, data + length);
    }
    CHECK_HR(buffer->Unlock());
    return PrepareAccessUnit(frame);
  }

  // A recovering viewer needs parameter sets on every random access point.
  bool PrepareAccessUnit(EncodedFrame& frame) {
    auto& data = frame.bytes;
    std::size_t parameters = data.size();
    for (std::size_t pos = 0; pos + 4 < data.size(); ++pos) {
      if (data[pos] || data[pos + 1] || data[pos + 2] != 1) continue;
      const int type = (data[pos + 3] >> 1) & 63;
      const auto start = pos > 0 && data[pos - 1] == 0 ? pos - 1 : pos;
      if (type == 32) parameters = start;
      if (type > 31) continue;
      frame.key_frame = type >= 16 && type <= 21;
      if (!frame.key_frame) return true;
      if (parameters < start) {
        headers_.assign(data.begin() + parameters, data.begin() + start);
      } else if (!headers_.empty()) {
        data.insert(data.begin(), headers_.begin(), headers_.end());
      } else {
        return false;
      }
      return true;
    }
    return false;
  }

  const CaptureProfile& profile_;
  HANDLE timer_ = nullptr;
  UINT width_ = 0;
  UINT height_ = 0;
  bool have_frame_ = false;
  std::vector<std::uint8_t> headers_;
  ComPtr<IDXGIOutputDuplication> desktop_;
  ComPtr<ID3D11Device> device_;
  ComPtr<ID3D11DeviceContext> context_;
  ComPtr<ID3D11VideoDevice> video_;
  ComPtr<ID3D11VideoContext> processor_context_;
  ComPtr<ID3D11VideoProcessorEnumerator> formats_;
  ComPtr<ID3D11VideoProcessor> processor_;
  ComPtr<ID3D11Texture2D> source_;
  ComPtr<ID3D11VideoProcessorInputView> input_;
  ComPtr<IMFDXGIDeviceManager> manager_;
  ComPtr<IMFActivate> activation_;
  ComPtr<IMFTransform> encoder_;
  ComPtr<IMFMediaEventGenerator> events_;
  ComPtr<ICodecAPI> codec_;
};

}  // namespace

bool RunHevcCapture(const CaptureProfile& profile, bool probe,
                    const std::atomic<bool>& stop,
                    std::atomic<bool>& key_frame,
                    const std::function<void(EncodedFrame)>& emit) {
  if (profile.width < 320 || profile.height < 240 ||
      profile.width > 7680 || profile.height > 7680 ||
      profile.width * profile.height > 8294400 ||
      profile.width % 2 || profile.height % 2 ||
      !profile.fps || profile.fps > 240 || !profile.bitrate) {
    return false;
  }
  CHECK_HR(CoInitializeEx(nullptr, COINIT_MULTITHREADED));
  bool ready = false;
  if (SUCCEEDED(MFStartup(MF_VERSION, MFSTARTUP_LITE))) {
    {
      Capture capture(profile);
      ready = capture.Open(probe) && capture.Run(probe, stop, key_frame, emit);
    }
    MFShutdown();
  }
  CoUninitialize();
  return ready;
}

}  // namespace psh
