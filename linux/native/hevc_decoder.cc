#include "hevc_decoder.h"

#include <algorithm>
#include <cstring>
#include <map>
#include <mutex>
#include <vector>

#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#endif

#ifdef PSH_HAS_LIBYUV
#include <libyuv/convert_argb.h>
#include <libyuv/scale.h>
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
  struct Frame {
    uint8_t* data;
    int width;
    int height;
    int64_t sequence = 0;
    int64_t ready_us = 0;
  };

  Pixels(int width, int height, int max_age_us)
      : width(width), height(height), max_age_us_(max_age_us) {
    const size_t stride = width * height * 4 + AV_INPUT_BUFFER_PADDING_SIZE;
    // Flutter may sample the texture before the first frame arrives.
    storage_ = static_cast<uint8_t*>(g_try_malloc0_n(max_age_us ? 4 : 3, stride));
    if (storage_) {
      writing = {storage_, width, height};
      pending_ = {storage_ + stride, width, height};
      reading_ = {storage_ + stride * 2, width, height};
      if (max_age_us) previous_ = {storage_ + stride * 3, width, height};
    }
  }

  ~Pixels() { g_free(storage_); }

  void Publish() {
    std::lock_guard<std::mutex> lock(mutex_);
    if (max_age_us_) {
      writing.ready_us = g_get_monotonic_time();
      if (changed_) std::swap(previous_, pending_);
    }
    std::swap(writing, pending_);
    changed_ = true;
  }

  // Keep the stride and dimensions paired with the buffer across resizes.
  Frame Read(bool* redraw = nullptr) {
    std::lock_guard<std::mutex> lock(mutex_);
    const bool unique = changed_;
    if (changed_) {
      // A late GTK paint may straddle two completions. Preserve their order
      // only while the older frame is fresh. Never wait for another frame.
      if (redraw && previous_.ready_us &&
          g_get_monotonic_time() - previous_.ready_us <= max_age_us_) {
        std::swap(previous_, reading_);
        *redraw = true;
      } else {
        std::swap(pending_, reading_);
        changed_ = false;
      }
      previous_.ready_us = 0;
    }
    if (reading_.sequence > 0) {
      RecordLocked({2, g_get_monotonic_time(), reading_.sequence,
                    reading_.sequence, unique ? 1 : 0});
    }
    return reading_;
  }

  // Match the native timing records consumed by _NativeHevcBenchmark.
  void RecordDecode(int64_t sequence, int64_t start, int64_t convert, bool ready) {
    const auto end = g_get_monotonic_time();
    if (!convert) convert = end;
    std::lock_guard<std::mutex> lock(mutex_);
    RecordLocked({1, sequence, start, end, convert - start, 0, end - convert,
                  0, ready ? 1 : 0, ready ? sequence : 0, ready ? sequence : 0});
  }

  FlValue* TakeTrace() {
    std::lock_guard<std::mutex> lock(mutex_);
    trace_.push_back(lost_);
    auto* batch = fl_value_new_int64_list(trace_.data(), trace_.size());
    trace_.clear();
    lost_ = 0;
    return batch;
  }

  const int width;
  const int height;
  Frame writing{};

 private:
  void RecordLocked(std::initializer_list<int64_t> record) {
    if (trace_.size() + record.size() <= 65536) {
      trace_.insert(trace_.end(), record);
    } else {
      ++lost_;
    }
  }

  std::mutex mutex_;
  std::vector<int64_t> trace_;
  int64_t lost_ = 0;
  uint8_t* storage_ = nullptr;
  const int max_age_us_;
  Frame previous_{};
  Frame pending_{};
  Frame reading_{};
  bool changed_ = false;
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
  Decoder(int width, int height, int fps, bool native_view)
      // Allow one refresh plus a third for jitter (11.1 ms at 120 Hz).
      : pixels(width, height, native_view && fps > 60 ? 4000000 / (3 * fps) : 0),
        native_view_(native_view),
        budget_us_(1000000 / fps), hardware_(fps <= 60) {}

  ~Decoder() {
    sws_freeContext(converter_);
    av_frame_free(&scaled_);
    av_frame_free(&download_);
    av_frame_free(&decoded_);
    av_packet_free(&packet_);
    avcodec_free_context(&context_);
  }

  bool Ready() const {
    return pixels.writing.data && decoded_ && download_ && packet_ && codec_;
  }

  Result Decode(const uint8_t* data, int size, int64_t timestamp, bool key,
                const GdkRectangle& viewport, int64_t sequence) {
    if (need_key_ && !key) return Result::kNeedKeyFrame;
    // At high refresh rates a synchronous GPU readback can cost more than
    // decoding on the CPU. Only change decoders at an independent frame.
    if (key && switch_pending_) {
      hardware_ = !hardware_;
      switch_pending_ = false;
      avcodec_free_context(&context_);
    }
    if (!context_ && !Open(hardware_)) return Result::kFailed;
    av_packet_unref(packet_);
    if (av_new_packet(packet_, size) < 0) return Result::kFailed;
    std::memcpy(packet_->data, data, size);
    packet_->pts = timestamp;
    if (key) packet_->flags |= AV_PKT_FLAG_KEY;
    // Resize YUV on the worker before expanding to RGB. In particular,
    // 5120x1440 -> 3840x1080 uses libyuv's vectorized 3/4 scaler.
    const bool downscale = native_view_ && viewport.width >= 2 &&
        viewport.height >= 2 && viewport.width <= pixels.width &&
        viewport.height <= pixels.height;
    pixels.writing.width = downscale ? viewport.width : pixels.width;
    pixels.writing.height = downscale ? viewport.height : pixels.height;
    const auto start = g_get_monotonic_time();
    pixels.writing.sequence = sequence;
    convert_start_ = 0;
    auto result = Submit();
    if ((result == Result::kNeedKeyFrame || result == Result::kFailed) &&
        context_->hw_device_ctx) {
      // A render node can be present without a usable HEVC driver.
      sampling_ = false;
      if (!Open(false)) return Result::kFailed;
      result = key ? Submit() : Result::kNeedKeyFrame;
    }
    if (sequence > 0) {
      pixels.RecordDecode(sequence, start, convert_start_, result == Result::kReady);
    }
    need_key_ = result == Result::kNeedKeyFrame || result == Result::kFailed;
    if (need_key_) avcodec_flush_buffers(context_);
    if (sampling_ && result == Result::kReady && !key) {
      Measure(g_get_monotonic_time() - start);
    }
    return result;
  }

  Pixels pixels;

 private:
  // Compare sustained decode and conversion costs, excluding keyframe spikes.
  // Try VAAPI once if software misses the budget, then keep the faster path.
  void Measure(int64_t elapsed_us) {
    total_us_ += elapsed_us;
    if (++samples_ < 30) return;
    if (!hardware_) {
      if (total_us_ > samples_ * budget_us_) {
        software_us_ = total_us_;
        switch_pending_ = true;
      }
    } else {
      switch_pending_ = total_us_ >= software_us_;
    }
    sampling_ = false;
  }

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
    if (avcodec_open2(context_, codec_, nullptr) == 0) {
      if (hardware && software_us_ > 0) {
        sampling_ = context_->hw_device_ctx != nullptr;
        samples_ = 0;
        total_us_ = 0;
      }
      return true;
    }
    avcodec_free_context(&context_);
    return hardware && Open(false);
  }

  Result Submit() {
    if (avcodec_send_packet(context_, packet_) < 0) return Result::kNeedKeyFrame;
    const int status = avcodec_receive_frame(context_, decoded_);
    if (status == AVERROR(EAGAIN)) return Result::kBuffered;
    if (status < 0) return Result::kNeedKeyFrame;
    if (pixels.writing.sequence > 0) convert_start_ = g_get_monotonic_time();
    const Result result = Convert();
    av_frame_unref(decoded_);
    av_frame_unref(download_);
    if (result == Result::kReady) pixels.Publish();
    return result;
  }

#ifdef PSH_HAS_LIBYUV
  // The decoder owns the scratch frame and reuses it until the view changes.
  bool PrepareScale(AVPixelFormat format, int width, int height) {
    if (!scaled_) scaled_ = av_frame_alloc();
    if (!scaled_) return false;
    if (scaled_->width == width && scaled_->height == height &&
        scaled_->format == format && scaled_->data[0]) return true;
    av_frame_unref(scaled_);
    scaled_->format = format;
    scaled_->width = width;
    scaled_->height = height;
    return av_frame_get_buffer(scaled_, 32) == 0;
  }

  // Reuse idle slice workers after receive_frame. Each writes disjoint rows.
  struct Conversion {
    const AVFrame* src;
    AVFrame* scaled;
    Pixels::Frame out;
    const libyuv::YuvConstants* matrix;
    bool nv12;
    bool argb;
    int strips;

    static int Run(AVCodecContext*, void* data, int index, int) {
      return static_cast<Conversion*>(data)->Rows(index);
    }

    int Rows(int index) const {
      const int height = out.height / strips;
      const int y = index * height;
      const auto plane = [](const AVFrame* frame, int p, int row) {
        return frame->data[p] + (p == 0 ? row : row / 2) * frame->linesize[p];
      };
      if (scaled) {
        const int rows = src->height / strips;
        const int start = index * rows;
        const int status = nv12
            ? libyuv::NV12Scale(
                plane(src, 0, start), src->linesize[0], plane(src, 1, start),
                src->linesize[1], src->width, rows, plane(scaled, 0, y),
                scaled->linesize[0], plane(scaled, 1, y), scaled->linesize[1],
                out.width, height, libyuv::kFilterBilinear)
            : libyuv::I420Scale(
                plane(src, 0, start), src->linesize[0], plane(src, 1, start),
                src->linesize[1], plane(src, 2, start), src->linesize[2],
                src->width, rows, plane(scaled, 0, y), scaled->linesize[0],
                plane(scaled, 1, y), scaled->linesize[1], plane(scaled, 2, y),
                scaled->linesize[2], out.width, height, libyuv::kFilterBox);
        if (status != 0) return -1;
      }
      const AVFrame* frame = scaled ? scaled : src;
      auto* dst = out.data + y * out.width * 4;
      if (nv12) {
        const auto convert = argb ? libyuv::NV12ToARGBMatrix : libyuv::NV21ToARGBMatrix;
        return convert(plane(frame, 0, y), frame->linesize[0], plane(frame, 1, y),
                       frame->linesize[1], dst, out.width * 4, matrix, out.width, height);
      }
      const int u = argb ? 1 : 2;
      const int v = argb ? 2 : 1;
      return libyuv::I420ToARGBMatrix(
          plane(frame, 0, y), frame->linesize[0], plane(frame, u, y),
          frame->linesize[u], plane(frame, v, y), frame->linesize[v],
          dst, out.width * 4, matrix, out.width, height);
    }
  };
#endif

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
    const auto& out = pixels.writing;
#ifdef PSH_HAS_LIBYUV
    const bool resize = out.width != pixels.width || out.height != pixels.height;
    if (resize && !PrepareScale(format, out.width, out.height)) return Result::kFailed;
    // Cairo uses native ARGB. Flutter needs RGBA bytes, obtained by
    // swapping U/V and using the mirrored color coefficients.
    const auto* matrix = native_view_
        ? (bt709 ? (full_range ? &libyuv::kYuvF709Constants : &libyuv::kYuvH709Constants)
                 : (full_range ? &libyuv::kYuvJPEGConstants : &libyuv::kYuvI601Constants))
        : (bt709 ? (full_range ? &libyuv::kYvuF709Constants : &libyuv::kYvuH709Constants)
                 : (full_range ? &libyuv::kYvuJPEGConstants : &libyuv::kYvuI601Constants));
    // Split only exact, chroma-aligned ratios so filters never have seams.
    const bool three_quarters = 4 * out.width == 3 * source->width &&
                                4 * out.height == 3 * source->height;
    const bool parallel = (!resize || three_quarters) && source->height % 8 == 0 &&
                          out.height % 8 == 0 && out.width * out.height >= 1920 * 1080 &&
                          (context_->active_thread_type & FF_THREAD_SLICE) &&
                          context_->execute2 && context_->thread_count >= 4;
    Conversion job{source, resize ? scaled_ : nullptr, out, matrix,
                   format == AV_PIX_FMT_NV12, native_view_, parallel ? 4 : 1};
    if (!parallel) return job.Rows(0) == 0 ? Result::kReady : Result::kFailed;
    int status[4] = {};
    if (context_->execute2(context_, Conversion::Run, &job, status, 4) < 0 ||
        std::any_of(status, status + 4, [](int value) { return value != 0; })) {
      return Result::kFailed;
    }
    return Result::kReady;
#else
    converter_ = sws_getCachedContext(converter_, pixels.width, pixels.height,
                                      format, out.width, out.height,
                                      native_view_ ? AV_PIX_FMT_BGRA : AV_PIX_FMT_RGBA,
                                      SWS_FAST_BILINEAR,
                                      nullptr, nullptr, nullptr);
    if (!converter_) return Result::kFailed;
    const int matrix = bt709 ? SWS_CS_ITU709 : SWS_CS_DEFAULT;
    const int* coefficients = sws_getCoefficients(matrix);
    if (sws_setColorspaceDetails(converter_, coefficients, full_range,
                                 coefficients, 1, 0, 1 << 16, 1 << 16) < 0) {
      return Result::kFailed;
    }
    uint8_t* output[] = {out.data, nullptr, nullptr, nullptr};
    int strides[] = {out.width * 4, 0, 0, 0};
    const int rows = sws_scale(converter_, source->data, source->linesize, 0,
                               pixels.height, output, strides);
    return rows == out.height ? Result::kReady : Result::kFailed;
#endif
  }

  const bool native_view_;
  const int budget_us_;
  bool hardware_;
  bool sampling_ = !hardware_;
  bool switch_pending_ = false;
  int samples_ = 0;
  int64_t total_us_ = 0;
  int64_t software_us_ = 0;
  int64_t convert_start_ = 0;

  const AVCodec* codec_ = avcodec_find_decoder(AV_CODEC_ID_HEVC);
  AVCodecContext* context_ = nullptr;
  AVPacket* packet_ = av_packet_alloc();
  AVFrame* decoded_ = av_frame_alloc();
  AVFrame* download_ = av_frame_alloc();
  AVFrame* scaled_ = nullptr;
  SwsContext* converter_ = nullptr;
  bool need_key_ = true;
};

// The channel, raster thread and outstanding tasks each retain the texture.
// The platform thread owns the registrar, viewport and submission count.
struct HevcTexture {
  FlPixelBufferTexture parent;
  Decoder* decoder;
  FlTextureRegistrar* registrar;
  GtkWidget* view;
  GdkRectangle viewport;
  gulong draw_handler;
  GThreadPool* worker;
  unsigned pending;
};

struct HevcTextureClass {
  FlPixelBufferTextureClass parent;
};

G_DEFINE_TYPE(HevcTexture, hevc_texture, fl_pixel_buffer_texture_get_type())

// Wayland composites Flutter's transparent subsurface above the GTK window.
// Paint video in the parent at the monitor's cadence, independently of
// Flutter's 60 Hz texture sampling. Flutter still renders all controls.
gboolean DrawVideo(GtkWidget* view, cairo_t* cr, gpointer data) {
  auto* texture = static_cast<HevcTexture*>(data);
  const auto& rect = texture->viewport;
  if (rect.width <= 0 || rect.height <= 0) return FALSE;
  bool redraw = false;
  const auto pixels = texture->decoder->pixels.Read(&redraw);
  if (redraw) {
    // Both completions may have queued the same paint. Ensure the final
    // pending frame is displayed even if the source now goes idle.
    gtk_widget_add_tick_callback(view, [](GtkWidget* widget, GdkFrameClock*, gpointer) -> gboolean {
      gtk_widget_queue_draw(widget);
      return G_SOURCE_REMOVE;
    }, nullptr, nullptr);
  }
  auto* frame = cairo_image_surface_create_for_data(
      pixels.data, CAIRO_FORMAT_RGB24, pixels.width,
      pixels.height, pixels.width * 4);
  const double scale = gtk_widget_get_scale_factor(view);
  cairo_save(cr);
  cairo_translate(cr, rect.x / scale, rect.y / scale);
  cairo_scale(cr, rect.width / (scale * pixels.width),
              rect.height / (scale * pixels.height));
  cairo_set_source_surface(cr, frame, 0, 0);
  cairo_pattern_set_filter(cairo_get_source(cr), CAIRO_FILTER_BILINEAR);
  cairo_rectangle(cr, 0, 0, pixels.width, pixels.height);
  cairo_fill(cr);
  cairo_restore(cr);
  cairo_surface_destroy(frame);
  return FALSE;
}

gboolean CopyPixels(FlPixelBufferTexture* texture, const uint8_t** buffer,
                    uint32_t* width, uint32_t* height, GError** error) {
  const auto pixels = reinterpret_cast<HevcTexture*>(texture)->decoder->pixels.Read();
  *buffer = pixels.data;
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

struct Submission {
  HevcTexture* texture;
  GdkRectangle viewport;
};

// A single FIFO worker preserves HEVC reference order. It may start the next
// frame while GTK delivers the previous reply and paints the latest pixels.
void DecodeFrame(gpointer data, gpointer) {
  g_autoptr(GTask) task = G_TASK(data);
  auto* job = static_cast<Submission*>(g_task_get_task_data(task));
  auto* call = FL_METHOD_CALL(g_task_get_source_object(task));
  auto* args = fl_method_call_get_args(call);
  auto* bytes = Field(args, "data", FL_VALUE_TYPE_UINT8_LIST);
  const size_t size = bytes ? fl_value_get_length(bytes) : 0;
  auto* key = Field(args, "keyFrame", FL_VALUE_TYPE_BOOL);
  const int64_t timestamp = Integer(args, "timestampUs");
  Result result = Result::kFailed;
  if (key && timestamp >= 0 && size >= 6 && size <= kMaxAccessUnitBytes) {
    const auto* payload = fl_value_get_uint8_list(bytes);
    if (payload[0] == 0 && payload[1] == 0 &&
        (payload[2] == 1 || (payload[2] == 0 && payload[3] == 1))) {
      result = job->texture->decoder->Decode(payload, size, timestamp,
                                             fl_value_get_bool(key), job->viewport,
                                             Integer(args, "traceSequence"));
    }
  }
  g_task_return_int(task, static_cast<int>(result));
}

void FinishFrame(GObject* source, GAsyncResult* result, gpointer) {
  auto* call = FL_METHOD_CALL(source);
  auto* task = G_TASK(result);
  auto* texture = static_cast<Submission*>(g_task_get_task_data(task))->texture;
  --texture->pending;
  const auto status = static_cast<Result>(g_task_propagate_int(task, nullptr));
  bool presented = false;
  if (texture->registrar) {
    if (status == Result::kFailed) return Reject(call);
    if (status == Result::kNeedKeyFrame) return Reject(call, kKeyFrameError);
    if (status == Result::kReady) {
      if (texture->view) {
        gtk_widget_queue_draw(texture->view);
        presented = true;
      } else {
        presented = fl_texture_registrar_mark_texture_frame_available(
            texture->registrar, FL_TEXTURE(texture));
      }
      if (!presented) return Reject(call);
    }
  }
  g_autoptr(FlValue) value = fl_value_new_bool(presented);
  fl_method_call_respond_success(call, value, nullptr);
}

class Channel {
 public:
  Channel(FlView* view, FlTextureRegistrar* registrar)
      : registrar_(FL_TEXTURE_REGISTRAR(g_object_ref(registrar))) {
#ifdef GDK_WINDOWING_WAYLAND
    if (GDK_IS_WAYLAND_DISPLAY(gtk_widget_get_display(GTK_WIDGET(view)))) {
      view_ = GTK_WIDGET(view);
      g_object_add_weak_pointer(G_OBJECT(view_), reinterpret_cast<gpointer*>(&view_));
    }
#endif
  }

  ~Channel() {
    for (auto& entry : textures_) Close(entry.second);
    if (view_) g_object_remove_weak_pointer(G_OBJECT(view_), reinterpret_cast<gpointer*>(&view_));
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
    } else if (std::strcmp(method, "setNativeHevcViewport") == 0) {
      bool enabled = it != textures_.end() && it->second->view;
      if (enabled) {
        auto* texture = it->second;
        texture->viewport = {static_cast<int>(Integer(args, "x")),
                             static_cast<int>(Integer(args, "y")),
                             static_cast<int>(Integer(args, "width")),
                             static_cast<int>(Integer(args, "height"))};
        gtk_widget_queue_draw(texture->view);
      }
      g_autoptr(FlValue) result = fl_value_new_bool(enabled);
      fl_method_call_respond_success(call, result, nullptr);
    } else if (std::strcmp(method, "takeNativeHevcTrace") == 0) {
      if (it == textures_.end()) return Reject(call);
      g_autoptr(FlValue) result = it->second->decoder->pixels.TakeTrace();
      fl_method_call_respond_success(call, result, nullptr);
    } else if (std::strcmp(method, "pushNativeHevcFrame") == 0) {
      if (it == textures_.end()) return Reject(call);
      auto* texture = it->second;
      if (texture->pending >= 2) return Reject(call, kKeyFrameError);
      if (!texture->worker) {
        g_autoptr(GError) error = nullptr;
        texture->worker = g_thread_pool_new(DecodeFrame, nullptr, 1, TRUE, &error);
        if (error || !texture->worker) {
          if (texture->worker) g_thread_pool_free(texture->worker, TRUE, FALSE);
          texture->worker = nullptr;
          return Reject(call);
        }
      }
      ++texture->pending;
      auto* task = g_task_new(call, nullptr, FinishFrame, nullptr);
      auto* job = new Submission{texture, texture->viewport};
      g_object_ref(texture);
      g_task_set_task_data(task, job, [](gpointer data) {
        auto* job = static_cast<Submission*>(data);
        g_object_unref(job->texture);
        delete job;
      });
      g_thread_pool_push(texture->worker, task, nullptr);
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
    auto* native = Field(args, "nativeSurface", FL_VALUE_TYPE_BOOL);
    const bool use_view = view_ && native && fl_value_get_bool(native);
    texture->decoder = new Decoder(width, height, fps, use_view);
    if (!texture->decoder->Ready() ||
        !fl_texture_registrar_register_texture(registrar_, FL_TEXTURE(texture))) {
      g_object_unref(texture);
      return Reject(call);
    }
    texture->registrar = registrar_;
    if (use_view) {
      texture->view = view_;
      g_object_add_weak_pointer(G_OBJECT(view_), reinterpret_cast<gpointer*>(&texture->view));
      texture->draw_handler = g_signal_connect_after(view_, "draw", G_CALLBACK(DrawVideo), texture);
    }
    const int64_t id = fl_texture_get_id(FL_TEXTURE(texture));
    textures_.emplace(id, texture);
    g_autoptr(FlValue) value = fl_value_new_int(id);
    fl_method_call_respond_success(call, value, nullptr);
  }

  void Close(HevcTexture* texture) {
    if (texture->worker) g_thread_pool_free(texture->worker, FALSE, FALSE);
    if (texture->view) {
      g_signal_handler_disconnect(texture->view, texture->draw_handler);
      g_object_remove_weak_pointer(G_OBJECT(texture->view), reinterpret_cast<gpointer*>(&texture->view));
      gtk_widget_queue_draw(texture->view);
      texture->view = nullptr;
    }
    texture->registrar = nullptr;
    fl_texture_registrar_unregister_texture(registrar_, FL_TEXTURE(texture));
    g_object_unref(texture);
  }

  GtkWidget* view_ = nullptr;
  FlTextureRegistrar* registrar_;
  std::map<int64_t, HevcTexture*> textures_;
};
}  // namespace

void RegisterHevcDecoder(FlView* view, FlBinaryMessenger* messenger,
                         FlTextureRegistrar* registrar) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel = fl_method_channel_new(
      messenger, "punk_stream_hopper/linux/hevc_decoder", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      channel,
      [](FlMethodChannel*, FlMethodCall* call, gpointer data) {
        static_cast<Channel*>(data)->Handle(call);
      },
      new Channel(view, registrar),
      [](gpointer data) { delete static_cast<Channel*>(data); });
}
