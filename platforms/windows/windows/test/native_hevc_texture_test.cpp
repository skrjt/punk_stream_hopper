#include "native_hevc_decoder.h"

#include <d3d11.h>
#include <dxgi.h>
#include <wrl/client.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <cstdlib>
#include <fstream>
#include <future>
#include <iostream>
#include <iterator>
#include <optional>
#include <string_view>
#include <thread>

namespace {

using Microsoft::WRL::ComPtr;
using punk_windows::NativeHevcDecoder;
using Status = NativeHevcDecoder::Status;
using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;

constexpr UINT kWidth = 5120;
constexpr UINT kHeight = 1440;
constexpr UINT kTile = 16;
constexpr UINT kColumns = 8;
constexpr UINT kRows = 6;
constexpr auto kFormat = DXGI_FORMAT_B8G8R8A8_UNORM;

struct AccessUnit {
  std::vector<std::uint8_t> bytes;
  bool key_frame = false;
};

std::vector<AccessUnit> ReadAccessUnits(std::ifstream& stream) {
  const std::vector<std::uint8_t> bytes((std::istreambuf_iterator<char>(stream)),
                                       std::istreambuf_iterator<char>{});
  std::vector<AccessUnit> frames;
  std::size_t start = 0;
  bool has_access_unit = false;
  bool key_frame = false;
  for (std::size_t offset = 0; offset + 4 < bytes.size(); ++offset) {
    if (bytes[offset] != 0 || bytes[offset + 1] != 0 || bytes[offset + 2] != 1) {
      continue;
    }
    const int type = (bytes[offset + 3] >> 1) & 63;
    if (type == 35) {
      const auto boundary = offset > 0 && bytes[offset - 1] == 0 ? offset - 1 : offset;
      if (has_access_unit) {
        frames.push_back({{bytes.begin() + start, bytes.begin() + boundary}, key_frame});
      } else if (boundary != 0) {
        return {};
      }
      start = boundary;
      has_access_unit = true;
      key_frame = false;
    } else if (16 <= type && type <= 23) {
      key_frame = true;
    }
  }
  if (has_access_unit) frames.push_back({{bytes.begin() + start, bytes.end()}, key_frame});
  return frames;
}

std::optional<std::uint64_t> ReadVisibleTexture(
    const FlutterDesktopGpuSurfaceDescriptor* descriptor, ID3D11Device& reader,
    ID3D11DeviceContext& context, ID3D11Texture2D& staging) {
  if (!descriptor || descriptor->width != kWidth || descriptor->height != kHeight) {
    return std::nullopt;
  }
  ComPtr<ID3D11Texture2D> shared;
  HRESULT hr = reader.OpenSharedResource(descriptor->handle, IID_PPV_ARGS(&shared));
  if (FAILED(hr)) return std::nullopt;

  for (UINT row = 0; row < kRows; ++row) {
    for (UINT column = 0; column < kColumns; ++column) {
      const UINT x = kWidth * (2 * column + 1) / (2 * kColumns) - kTile / 2;
      const UINT y = kHeight * (2 * row + 1) / (2 * kRows) - kTile / 2;
      const D3D11_BOX box{x, y, 0, x + kTile, y + kTile, 1};
      context.CopySubresourceRegion(&staging, 0, column * kTile, row * kTile, 0,
                                    shared.Get(), 0, &box);
    }
  }
  D3D11_MAPPED_SUBRESOURCE mapped{};
  hr = context.Map(&staging, 0, D3D11_MAP_READ, 0, &mapped);
  if (FAILED(hr)) return std::nullopt;

  auto* pixels = static_cast<const std::uint8_t*>(mapped.pData);
  std::uint64_t checksum = 14695981039346656037ull;
  bool opaque = true;
  for (UINT y = 0; y < kRows * kTile; y += 8) {
    for (UINT x = 0; x < kColumns * kTile; x += 8) {
      const auto* pixel = pixels + y * mapped.RowPitch + x * 4;
      opaque = opaque && pixel[3] == 255;
      for (int channel = 0; channel < 3; ++channel) {
        checksum ^= pixel[channel];
        checksum *= 1099511628211ull;
      }
    }
  }
  context.Unmap(&staging, 0);
  if (!opaque) return std::nullopt;
  return checksum;
}

bool PushFrame(NativeHevcDecoder& decoder, const AccessUnit& unit,
               std::int64_t timestamp) {
  auto reply = std::make_shared<std::promise<Status>>();
  auto ready = reply->get_future();
  decoder.Push(unit.bytes, timestamp, unit.key_frame,
               [reply](Status status, const std::string& message) {
                 if (status == Status::kFailed) std::cerr << message << '\n';
                 reply->set_value(status);
               });
  return ready.wait_for(1s) == std::future_status::ready &&
         ready.get() == Status::kReady;
}

bool MatchesLuma(
    const FlutterDesktopGpuSurfaceDescriptor* descriptor, ID3D11Device& reader,
    ID3D11DeviceContext& context, ID3D11Texture2D& staging,
    const std::array<int, 8>& expected) {
  if (!descriptor || descriptor->width != kWidth || descriptor->height != kHeight) {
    return false;
  }
  ComPtr<ID3D11Texture2D> texture;
  if (FAILED(reader.OpenSharedResource(descriptor->handle, IID_PPV_ARGS(&texture)))) {
    return false;
  }
  for (UINT pixel = 0; pixel < expected.size(); ++pixel) {
    const UINT x = kWidth * (2 * pixel + 1) / (2 * static_cast<UINT>(expected.size()));
    const D3D11_BOX box{x, kHeight / 2, 0, x + 1, kHeight / 2 + 1, 1};
    context.CopySubresourceRegion(&staging, 0, pixel, 0, 0, texture.Get(), 0, &box);
  }
  D3D11_MAPPED_SUBRESOURCE mapped{};
  if (FAILED(context.Map(&staging, 0, D3D11_MAP_READ, 0, &mapped))) return false;
  auto* pixels = static_cast<const std::uint8_t*>(mapped.pData);
  bool ok = true;
  for (std::size_t index = 0; index < expected.size(); ++index) {
    const auto* pixel = pixels + index * 4;
    if (pixel[3] != 255 || std::abs(int(pixel[2]) - expected[index]) > 1) {
      std::cerr << "Luma bar " << index << ": got " << int(pixel[2])
                << ", expected " << expected[index] << '\n';
      ok = false;
    }
  }
  context.Unmap(&staging, 0);
  return ok;
}

}  // namespace

int main(int argc, char** argv) {
  const bool luma_test = argc == 4 && std::string_view(argv[1]) == "--luma";
  if (!luma_test && (argc < 2 || argc > 3)) {
    std::cerr << "Pass the path to a moving HEVC Annex B 5120x1440 fixture and optionally its requested FPS.\n";
    return 1;
  }
  const int fps = argc == 3 ? std::atoi(argv[2]) : 60;
  if (fps < 1 || fps > 120) return 1;
  std::ifstream file(argv[luma_test ? 2 : 1], std::ios::binary);
  const auto frames = ReadAccessUnits(file);
  if (frames.size() < (luma_test ? 1u : 2u) || !frames.front().key_frame) {
    std::cerr << "Fixture must contain AUDs and begin with a random access frame.\n";
    return 1;
  }

  ComPtr<IDXGIFactory1> factory;
  ComPtr<IDXGIAdapter1> adapter;
  if (FAILED(CreateDXGIFactory1(IID_PPV_ARGS(&factory))) ||
      FAILED(factory->EnumAdapters1(0, &adapter))) {
    std::cerr << "Could not find the default DXGI adapter.\n";
    return 2;
  }
  std::string error;
  auto decoder = NativeHevcDecoder::Create(adapter.Get(), kWidth, kHeight,
                                           static_cast<UINT>(fps), error);
  if (!decoder) {
    std::cerr << "Native decoder could not start: " << error << '\n';
    return 2;
  }

  ComPtr<ID3D11Device> reader;
  ComPtr<ID3D11DeviceContext> context;
  if (FAILED(D3D11CreateDevice(adapter.Get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr,
                              D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0,
                              D3D11_SDK_VERSION, &reader, nullptr, &context))) {
    return 2;
  }
  D3D11_TEXTURE2D_DESC staging_desc{};
  staging_desc.Width = kColumns * kTile;
  staging_desc.Height = kRows * kTile;
  staging_desc.MipLevels = 1;
  staging_desc.ArraySize = 1;
  staging_desc.Format = kFormat;
  staging_desc.SampleDesc.Count = 1;
  staging_desc.Usage = D3D11_USAGE_STAGING;
  staging_desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
  ComPtr<ID3D11Texture2D> staging;
  if (FAILED(reader->CreateTexture2D(&staging_desc, nullptr, &staging))) return 2;

  if (luma_test) {
    std::ifstream full_range_file(argv[3], std::ios::binary);
    const auto full_range = ReadAccessUnits(full_range_file);
    if (full_range.empty() || !full_range.front().key_frame) return 1;
    constexpr std::array<int, 8> kLimited = {0, 0, 0, 19, 130, 242, 255, 255};
    constexpr std::array<int, 8> kFull = {0, 8, 16, 32, 128, 224, 240, 255};
    const auto check = [&](const AccessUnit& unit, std::int64_t timestamp,
                           const std::array<int, 8>& expected) {
      return PushFrame(*decoder, unit, timestamp) &&
             MatchesLuma(decoder->ReadTexture(), *reader.Get(), *context.Get(),
                         *staging.Get(), expected);
    };
    return check(frames.front(), 0, kLimited) &&
                   check(full_range.front(), 16667, kFull) &&
                   check(frames.front(), 33334, kLimited)
               ? 0
               : 5;
  }

  const auto cadence = std::chrono::microseconds(1000000 / fps);
  const auto start = Clock::now();
  constexpr int kFrames = 180;
  int visible = 0;
  int changes = 0;
  std::optional<std::uint64_t> last;
  std::vector<double> prepare_ms;
  for (int index = 0; index < kFrames; ++index) {
    std::this_thread::sleep_until(start + index * cadence);
    const auto frame_start = Clock::now();
    const auto& unit = frames[index % frames.size()];
    if (!PushFrame(*decoder, unit, index * cadence.count())) {
      std::cerr << "Decoder did not publish frame " << index << '\n';
      return 3;
    }
    if (index > 10) {
      prepare_ms.push_back(
          std::chrono::duration<double, std::milli>(Clock::now() - frame_start).count());
    }
    const auto current = ReadVisibleTexture(decoder->ReadTexture(), *reader.Get(),
                                            *context.Get(), *staging.Get());
    if (current) {
      ++visible;
      if (last && *last != *current) ++changes;
    }
    last = current;
  }
  const double elapsed = std::chrono::duration<double>(Clock::now() - start).count();
  std::this_thread::sleep_for(1s);
  const auto after_pause = ReadVisibleTexture(decoder->ReadTexture(), *reader.Get(),
                                              *context.Get(), *staging.Get());
  const bool kept_last_frame = last && last == after_pause;
  const auto resume_start = Clock::now();
  std::optional<std::uint64_t> resumed_texture;
  if (PushFrame(*decoder, frames[kFrames % frames.size()],
                (kFrames + fps) * cadence.count())) {
    resumed_texture = ReadVisibleTexture(decoder->ReadTexture(), *reader.Get(),
                                        *context.Get(), *staging.Get());
  }
  const bool resumed = resumed_texture && resumed_texture != after_pause;
  const double resume_ms =
      std::chrono::duration<double, std::milli>(Clock::now() - resume_start).count();
  std::sort(prepare_ms.begin(), prepare_ms.end());
  std::cout << "Requested " << fps << " FPS, received " << kFrames / elapsed
            << " FPS; opaque " << visible << "/" << kFrames
            << "; changed " << changes
            << "; retained after idle " << kept_last_frame
            << "; next visible frame " << resume_ms << " ms"
            << "; p50 " << prepare_ms[prepare_ms.size() / 2]
            << " ms; p95 " << prepare_ms[prepare_ms.size() * 95 / 100] << " ms\n";
  return visible == kFrames && changes >= kFrames / 2 && kept_last_frame && resumed
             ? 0
             : 4;
}
