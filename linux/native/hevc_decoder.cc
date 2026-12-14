#include "hevc_decoder.h"

#include <algorithm>
#include <cstring>
#include <map>
#include <mutex>

#ifdef PSH_HAS_LIBYUV
#include <libyuv/convert_argb.h>
#endif

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavutil/hwcontext.h>
#include <libswscale/swscale.h>
}

namespace {
constexpr size_t kMaxAccessUnitBytes = 2 * 1024 * 1024;
constexpr char kError[] = "linux_native_hevc";
constexpr char kKeyFrameError[] = "linux_native_hevc_keyframe";

enum class Result { kReady, kBuffered, kNeedKeyFrame, kFailed };

// The raster thread keeps its current RGBA buffer until its next read.
// Decoding can replace an unconsumed frame without blocking presentation.
class Pixels {
 public:
  Pixels(int width, int height) : width(width), height(height) {
    const size_t stride = width * height * 4 + AV_INPUT_BUFFER_PADDING_SIZE;
    storage_ = static_cast<uint8_t*>(g_try_malloc_n(3, stride));
    if (storage_) {
      writing = storage_;
      pending_ = storage_ + stride;
      reading_ = storage_ + stride * 2;
    }
  }

  ~Pixels() { g_free(storage_); }

  void Publish() {
    std::lock_guard<std::mutex> lock(mutex_);
    std::swap(writing, pending_);
    changed_ = true;
  }

  const uint8_t* Read() {
    std::lock_guard<std::mutex> lock(mutex_);
    if (changed_) {
      std::swap(pending_, reading_);
      changed_ = false;
      available_ = true;
    }
    return available_ ? reading_ : nullptr;
  }

  const int width;
  const int height;
  uint8_t* writing = nullptr;

 private:
  std::mutex mutex_;
  uint8_t* storage_ = nullptr;
  uint8_t* pending_ = nullptr;
  uint8_t* reading_ = nullptr;
  bool changed_ = false;
  bool available_ = false;
};

// Only the negotiated HEVC Main stream is accepted. FFmpeg retries this
// selection without VAAPI when the driver cannot initialize the profile.
AVPixelFormat SelectFormat(AVCodecContext* context, const AVPixelFormat* formats) {
  AVPixelFormat software = AV_PIX_FMT_NONE;
  bool vaapi = false;
  for (; *formats != AV_PIX_FMT_NONE; ++formats) {
    if (*formats == AV_PIX_FMT_VAAPI) vaapi = true;
    if (*formats == AV_PIX_FMT_YUV420P || *formats == AV_PIX_FMT_YUVJ420P) {
      software = *formats;
    }
  }
  if (software != AV_PIX_FMT_NONE && vaapi && context->hw_device_ctx) {
    return AV_PIX_FMT_VAAPI;
  }
  return software;
}

// Each decoder processes a single complete Annex B access unit at a time.
class Decoder {
 public:
  Decoder(int width, int height) : pixels(width, height) {}

  ~Decoder() {
    sws_freeContext(converter_);
    av_frame_free(&download_);
    av_frame_free(&decoded_);
    av_packet_free(&packet_);
    avcodec_free_context(&context_);
  }

  bool Ready() const {
    return pixels.writing && decoded_ && download_ && packet_ && codec_;
  }

  Result Decode(const uint8_t* data, int size, int64_t timestamp, bool key) {
    if (need_key_ && !key) return Result::kNeedKeyFrame;
    if (!context_ && !Open(true)) return Result::kFailed;
    av_packet_unref(packet_);
    if (av_new_packet(packet_, size) < 0) return Result::kFailed;
    std::memcpy(packet_->data, data, size);
    packet_->pts = timestamp;
    if (key) packet_->flags |= AV_PKT_FLAG_KEY;
    auto result = Submit();
    if ((result == Result::kNeedKeyFrame || result == Result::kFailed) &&
        context_->hw_device_ctx) {
      // A render node can be present without a usable HEVC driver.
      if (!Open(false)) return Result::kFailed;
      result = key ? Submit() : Result::kNeedKeyFrame;
    }
    need_key_ = result == Result::kNeedKeyFrame || result == Result::kFailed;
    if (need_key_) avcodec_flush_buffers(context_);
    return result;
  }

  Pixels pixels;

 private:
  bool Open(bool hardware) {
    avcodec_free_context(&context_);
    context_ = avcodec_alloc_context3(codec_);
    if (!context_) return false;
    context_->get_format = SelectFormat;
    context_->max_pixels = FFALIGN(pixels.width, 64) * FFALIGN(pixels.height, 64);
    context_->pkt_timebase = {1, 1000000};
    context_->flags |= AV_CODEC_FLAG_LOW_DELAY;
    context_->err_recognition = AV_EF_EXPLODE;
    // Frame threading adds a frame of delay for each additional worker.
    context_->thread_count = std::min(8u, g_get_num_processors());
    context_->thread_type = FF_THREAD_SLICE;
    if (hardware) {
      av_hwdevice_ctx_create(&context_->hw_device_ctx, AV_HWDEVICE_TYPE_VAAPI,
                             nullptr, nullptr, 0);
    }
    if (avcodec_open2(context_, codec_, nullptr) == 0) return true;
    avcodec_free_context(&context_);
    return hardware && Open(false);
  }

  Result Submit() {
    if (avcodec_send_packet(context_, packet_) < 0) return Result::kNeedKeyFrame;
    const int status = avcodec_receive_frame(context_, decoded_);
    if (status == AVERROR(EAGAIN)) return Result::kBuffered;
    if (status < 0) return Result::kNeedKeyFrame;
    const Result result = Convert();
    av_frame_unref(decoded_);
    av_frame_unref(download_);
    if (result == Result::kReady) pixels.Publish();
    return result;
  }

  Result Convert() {
    if (decoded_->width != pixels.width || decoded_->height != pixels.height) {
      return Result::kFailed;
    }
    if (decoded_->decode_error_flags || (decoded_->flags & AV_FRAME_FLAG_CORRUPT)) {
      return Result::kNeedKeyFrame;
    }
    AVFrame* source = decoded_;
    if (decoded_->format == AV_PIX_FMT_VAAPI) {
      if (av_hwframe_transfer_data(download_, decoded_, 0) < 0) {
        return Result::kFailed;
      }
      source = download_;
    }
    // Older libavcodec versions signal full range in the pixel format.
    auto format = static_cast<AVPixelFormat>(source->format);
    const bool full_range = decoded_->color_range == AVCOL_RANGE_JPEG ||
                            format == AV_PIX_FMT_YUVJ420P;
    if (format == AV_PIX_FMT_YUVJ420P) format = AV_PIX_FMT_YUV420P;
    if (format != AV_PIX_FMT_YUV420P && format != AV_PIX_FMT_NV12) {
      return Result::kFailed;
    }
    const bool bt709 = decoded_->colorspace == AVCOL_SPC_BT709;
#ifdef PSH_HAS_LIBYUV
    // libyuv's ABGR output has Flutter's RGBA byte order on little-endian CPUs.
    if (format == AV_PIX_FMT_YUV420P && !full_range) {
      const auto convert = bt709 ? libyuv::H420ToABGR : libyuv::I420ToABGR;
      const int status = convert(source->data[0], source->linesize[0],
                                 source->data[1], source->linesize[1],
                                 source->data[2], source->linesize[2],
                                 pixels.writing, pixels.width * 4,
                                 pixels.width, pixels.height);
      return status == 0 ? Result::kReady : Result::kFailed;
    }
#endif
    converter_ = sws_getCachedContext(converter_, pixels.width, pixels.height,
                                      format, pixels.width, pixels.height,
                                      AV_PIX_FMT_RGBA, SWS_FAST_BILINEAR,
                                      nullptr, nullptr, nullptr);
    if (!converter_) return Result::kFailed;
    const int matrix = bt709 ? SWS_CS_ITU709 : SWS_CS_DEFAULT;
    const int* coefficients = sws_getCoefficients(matrix);
    if (sws_setColorspaceDetails(converter_, coefficients, full_range,
                                 coefficients, 1, 0, 1 << 16, 1 << 16) < 0) {
      return Result::kFailed;
    }
    uint8_t* output[] = {pixels.writing, nullptr, nullptr, nullptr};
    int strides[] = {pixels.width * 4, 0, 0, 0};
    const int rows = sws_scale(converter_, source->data, source->linesize, 0,
                               pixels.height, output, strides);
    return rows == pixels.height ? Result::kReady : Result::kFailed;
  }

  const AVCodec* codec_ = avcodec_find_decoder(AV_CODEC_ID_HEVC);
  AVCodecContext* context_ = nullptr;
  AVPacket* packet_ = av_packet_alloc();
  AVFrame* decoded_ = av_frame_alloc();
  AVFrame* download_ = av_frame_alloc();
  SwsContext* converter_ = nullptr;
  bool need_key_ = true;
};

// The channel, raster thread and outstanding task each retain the texture.
// Only the platform thread reads or changes the registrar and busy flag.
struct HevcTexture {
  FlPixelBufferTexture parent;
  Decoder* decoder;
  FlTextureRegistrar* registrar;
  bool busy;
};

struct HevcTextureClass {
  FlPixelBufferTextureClass parent;
};

G_DEFINE_TYPE(HevcTexture, hevc_texture, fl_pixel_buffer_texture_get_type())

gboolean CopyPixels(FlPixelBufferTexture* texture, const uint8_t** buffer,
                    uint32_t* width, uint32_t* height, GError** error) {
  auto& pixels = reinterpret_cast<HevcTexture*>(texture)->decoder->pixels;
  *buffer = pixels.Read();
  *width = pixels.width;
  *height = pixels.height;
  return *buffer != nullptr;
}

void hevc_texture_class_init(HevcTextureClass* klass) {
  FL_PIXEL_BUFFER_TEXTURE_CLASS(klass)->copy_pixels = CopyPixels;
  G_OBJECT_CLASS(klass)->finalize = [](GObject* object) {
    delete reinterpret_cast<HevcTexture*>(object)->decoder;
    G_OBJECT_CLASS(hevc_texture_parent_class)->finalize(object);
  };
}

void hevc_texture_init(HevcTexture*) {}

FlValue* Field(FlValue* args, const char* name, FlValueType type) {
  if (!args || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) return nullptr;
  auto* value = fl_value_lookup_string(args, name);
  return value && fl_value_get_type(value) == type ? value : nullptr;
}

int64_t Integer(FlValue* args, const char* name) {
  auto* value = Field(args, name, FL_VALUE_TYPE_INT);
  return value ? fl_value_get_int(value) : -1;
}

void Reject(FlMethodCall* call, const char* code = kError) {
  fl_method_call_respond_error(call, code, nullptr, nullptr, nullptr);
}

void DecodeFrame(GTask* task, gpointer source, gpointer data, GCancellable*) {
  auto* texture = static_cast<HevcTexture*>(data);
  auto* args = fl_method_call_get_args(FL_METHOD_CALL(source));
  auto* bytes = Field(args, "data", FL_VALUE_TYPE_UINT8_LIST);
  const size_t size = bytes ? fl_value_get_length(bytes) : 0;
  auto* key = Field(args, "keyFrame", FL_VALUE_TYPE_BOOL);
  const int64_t timestamp = Integer(args, "timestampUs");
  Result result = Result::kFailed;
  if (key && timestamp >= 0 && size >= 6 && size <= kMaxAccessUnitBytes) {
    const auto* payload = fl_value_get_uint8_list(bytes);
    if (payload[0] == 0 && payload[1] == 0 &&
        (payload[2] == 1 || (payload[2] == 0 && payload[3] == 1))) {
      result = texture->decoder->Decode(payload, size, timestamp,
                                         fl_value_get_bool(key));
    }
  }
  g_task_return_int(task, static_cast<int>(result));
}

void FinishFrame(GObject* source, GAsyncResult* result, gpointer) {
  auto* call = FL_METHOD_CALL(source);
  auto* task = G_TASK(result);
  auto* texture = static_cast<HevcTexture*>(g_task_get_task_data(task));
  texture->busy = false;
  const auto status = static_cast<Result>(g_task_propagate_int(task, nullptr));
  bool presented = false;
  if (texture->registrar) {
    if (status == Result::kFailed) return Reject(call);
    if (status == Result::kNeedKeyFrame) return Reject(call, kKeyFrameError);
    if (status == Result::kReady) {
      presented = fl_texture_registrar_mark_texture_frame_available(
          texture->registrar, FL_TEXTURE(texture));
      if (!presented) return Reject(call);
    }
  }
  g_autoptr(FlValue) value = fl_value_new_bool(presented);
  fl_method_call_respond_success(call, value, nullptr);
}

class Channel {
 public:
  explicit Channel(FlTextureRegistrar* registrar)
      : registrar_(FL_TEXTURE_REGISTRAR(g_object_ref(registrar))) {}

  ~Channel() {
    for (auto& entry : textures_) Close(entry.second);
    g_object_unref(registrar_);
  }

  void Handle(FlMethodCall* call) {
    const char* method = fl_method_call_get_name(call);
    auto* args = fl_method_call_get_args(call);
    if (std::strcmp(method, "createNativeHevcDecoder") == 0) {
      return Create(call, args);
    }
    auto it = textures_.find(Integer(args, "textureId"));
    if (std::strcmp(method, "closeNativeHevcDecoder") == 0) {
      if (it != textures_.end()) {
        Close(it->second);
        textures_.erase(it);
      }
      fl_method_call_respond_success(call, nullptr, nullptr);
    } else if (std::strcmp(method, "pushNativeHevcFrame") == 0) {
      if (it == textures_.end()) return Reject(call);
      auto* texture = it->second;
      if (texture->busy) return Reject(call, kKeyFrameError);
      texture->busy = true;
      g_autoptr(GTask) task = g_task_new(call, nullptr, FinishFrame, nullptr);
      g_task_set_task_data(task, g_object_ref(texture), g_object_unref);
      g_task_run_in_thread(task, DecodeFrame);
    } else {
      fl_method_call_respond_not_implemented(call, nullptr);
    }
  }

 private:
  void Create(FlMethodCall* call, FlValue* args) {
    const auto width = Integer(args, "width");
    const auto height = Integer(args, "height");
    const auto fps = Integer(args, "fps");
    if (width < 2 || width > 7680 || width % 2 || height < 2 || height > 7680 ||
        height % 2 || width * height > 3840 * 2160 || fps < 1 || fps > 120) {
      return Reject(call);
    }
    auto* texture = static_cast<HevcTexture*>(
        g_object_new(hevc_texture_get_type(), nullptr));
    texture->decoder = new Decoder(width, height);
    if (!texture->decoder->Ready() ||
        !fl_texture_registrar_register_texture(registrar_, FL_TEXTURE(texture))) {
      g_object_unref(texture);
      return Reject(call);
    }
    texture->registrar = registrar_;
    const int64_t id = fl_texture_get_id(FL_TEXTURE(texture));
    textures_.emplace(id, texture);
    g_autoptr(FlValue) value = fl_value_new_int(id);
    fl_method_call_respond_success(call, value, nullptr);
  }

  void Close(HevcTexture* texture) {
    texture->registrar = nullptr;
    fl_texture_registrar_unregister_texture(registrar_, FL_TEXTURE(texture));
    g_object_unref(texture);
  }

  FlTextureRegistrar* registrar_;
  std::map<int64_t, HevcTexture*> textures_;
};
}  // namespace

void RegisterHevcDecoder(FlBinaryMessenger* messenger,
                         FlTextureRegistrar* registrar) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel = fl_method_channel_new(
      messenger, "punk_stream_hopper/linux/hevc_decoder", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      channel,
      [](FlMethodChannel*, FlMethodCall* call, gpointer data) {
        static_cast<Channel*>(data)->Handle(call);
      },
      new Channel(registrar),
      [](gpointer data) { delete static_cast<Channel*>(data); });
}
