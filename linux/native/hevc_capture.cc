#include "hevc_capture.h"

#include <algorithm>
#include <atomic>
#include <condition_variable>
#include <cstring>
#include <memory>
#include <mutex>
#include <vector>

#ifdef PSH_HAS_LIBYUV
#include <libyuv/convert.h>
#endif

extern "C" {
#include <libavcodec/avcodec.h>
#include <libswscale/swscale.h>
}

#include <sys/shm.h>
#include <xcb/shm.h>
#include <X11/extensions/Xfixes.h>

namespace {
struct Options {
  int width;
  int height;
  int fps;
  int bitrate;

  bool Read(FlValue* args) {
    if (!args || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) return false;
    auto integer = [args](const char* key, int maximum) {
      auto* value = fl_value_lookup_string(args, key);
      if (!value || fl_value_get_type(value) != FL_VALUE_TYPE_INT) return 0;
      const auto n = fl_value_get_int(value);
      return n > 0 && n <= maximum ? static_cast<int>(n) : 0;
    };
    auto* source = fl_value_lookup_string(args, "sourceId");
    width = integer("width", 7680);
    height = integer("height", 7680);
    fps = integer("fps", 120);
    bitrate = integer("bitrate", 100000000);
    return source && fl_value_get_type(source) == FL_VALUE_TYPE_STRING &&
           *fl_value_get_string(source) && width >= 16 && height >= 16 &&
           !(width % 2 || height % 2) && width * height <= 3840 * 2160 &&
           ((fps >= 1 && fps <= 60) || fps == 90 || fps == 120) && bitrate >= 1000;
  }
};

// A dedicated XCB connection keeps MIT-SHM errors local to the capture worker.
class ScreenImage {
 public:
  ~ScreenImage() {
    if (connection_) xcb_disconnect(connection_);
    if (pixels_) shmdt(pixels_);
    if (display_) XCloseDisplay(display_);
  }

  bool Open() {
    if (g_getenv("WAYLAND_DISPLAY") || g_strcmp0(g_getenv("XDG_SESSION_TYPE"), "wayland") == 0) return false;
    display_ = XOpenDisplay(nullptr);
    if (!display_ || ScreenCount(display_) != 1) return false;
    const int screen = DefaultScreen(display_);
    width = DisplayWidth(display_, screen);
    height = DisplayHeight(display_, screen);
    const auto* visual = DefaultVisual(display_, screen);
    int event, error, major, minor;
    if (width <= 0 || height <= 0 || width > 16384 || height > 16384 ||
        DefaultDepth(display_, screen) != 24 || ImageByteOrder(display_) != LSBFirst ||
        visual->red_mask != 0xff0000 || visual->green_mask != 0xff00 ||
        visual->blue_mask != 0xff || !XFixesQueryExtension(display_, &event, &error) ||
        !XFixesQueryVersion(display_, &major, &minor) || major < 1) {
      return false;
    }
    connection_ = xcb_connect(nullptr, nullptr);
    if (xcb_connection_has_error(connection_)) return false;
    const auto* shm = xcb_get_extension_data(connection_, &xcb_shm_id);
    if (!shm || !shm->present) return false;
    bytes_ = width * height * 4;
    const int id = shmget(IPC_PRIVATE, bytes_ * 2 + AV_INPUT_BUFFER_PADDING_SIZE, IPC_CREAT | 0600);
    if (id < 0) return false;
    auto* address = shmat(id, nullptr, 0);
    if (address != reinterpret_cast<void*>(-1)) {
      pixels_ = static_cast<uint8_t*>(address);
      segment_ = xcb_generate_id(connection_);
      auto attach = xcb_shm_attach_checked(connection_, segment_, id, 0);
      g_autofree auto* failure = xcb_request_check(connection_, attach);
      if (failure) segment_ = 0;
    }
    shmctl(id, IPC_RMID, nullptr);
    return segment_ != 0;
  }

  bool Read() {
    offset_ = bytes_ - offset_;
    const auto root = DefaultRootWindow(display_);
    const auto geometry = xcb_get_geometry(connection_, root);
    const auto image = xcb_shm_get_image(connection_, root, 0, 0, width, height,
                                         UINT32_MAX, XCB_IMAGE_FORMAT_Z_PIXMAP, segment_, offset_);
    xcb_flush(connection_);
    auto* cursor = XFixesGetCursorImage(display_);
    g_autofree auto* size = xcb_get_geometry_reply(connection_, geometry, nullptr);
    g_autofree auto* reply = xcb_shm_get_image_reply(connection_, image, nullptr);
    if (cursor) {
      DrawCursor(*cursor);
      XFree(cursor);
    }
    return size && size->width == width && size->height == height && reply && reply->size == bytes_;
  }

  // Alternate shared buffers so exact comparison includes the pointer without a frame copy.
  bool Unchanged() const { return memcmp(pixels_, pixels_ + bytes_, bytes_) == 0; }

  const uint8_t* Data() const { return pixels_ + offset_; }

  int width = 0;
  int height = 0;

 private:
  // XFixes supplies premultiplied ARGB pixels and a hotspot in cursor coordinates.
  void DrawCursor(const XFixesCursorImage& cursor) {
    const int x = cursor.x - cursor.xhot;
    const int y = cursor.y - cursor.yhot;
    for (int row = std::max(0, -y); row < std::min<int>(cursor.height, height - y); ++row) {
      for (int col = std::max(0, -x); col < std::min<int>(cursor.width, width - x); ++col) {
        const uint32_t pixel = cursor.pixels[row * cursor.width + col];
        const unsigned inverse = 255 - (pixel >> 24);
        auto* dst = pixels_ + offset_ + 4 * ((row + y) * width + col + x);
        for (int c = 0; c < 3; ++c) {
          dst[c] = ((pixel >> (8 * c)) & 255) + (dst[c] * inverse + 127) / 255;
        }
      }
    }
  }

  Display* display_ = nullptr;
  xcb_connection_t* connection_ = nullptr;
  xcb_shm_seg_t segment_ = 0;
  uint8_t* pixels_ = nullptr;
  size_t bytes_ = 0;
  size_t offset_ = 0;
};

// Both encoders emit Annex B access units with repeated parameter sets on IDR.
AVCodecContext* OpenEncoder(const Options& options, bool hardware) {
  auto* codec = avcodec_find_encoder_by_name(hardware ? "hevc_nvenc" : "libx265");
  if (!codec) return nullptr;
  auto* context = avcodec_alloc_context3(codec);
  if (!context) return nullptr;
  context->width = options.width;
  context->height = options.height;
  context->pix_fmt = AV_PIX_FMT_YUV420P;
  context->time_base = {1, G_USEC_PER_SEC};
  context->framerate = {options.fps, 1};
  context->bit_rate = options.bitrate;
  context->rc_max_rate = options.bitrate;
  context->rc_buffer_size = std::max(100000, options.bitrate / 4);
  context->gop_size = options.fps * 2;
  context->max_b_frames = 0;
  context->flags |= AV_CODEC_FLAG_LOW_DELAY;
  AVDictionary* parameters = nullptr;
  av_dict_set(&parameters, "preset", hardware ? "p1" : "ultrafast", 0);
  av_dict_set(&parameters, "tune", hardware ? "ull" : "zerolatency", 0);
  av_dict_set(&parameters, "forced-idr", "1", 0);
  if (hardware) {
    av_dict_set(&parameters, "zerolatency", "1", 0);
    av_dict_set(&parameters, "delay", "0", 0);
    av_dict_set(&parameters, "rc-lookahead", "0", 0);
    av_dict_set(&parameters, "rc", "cbr", 0);
  } else {
    av_dict_set(&parameters, "x265-params",
                "repeat-headers=1:annexb=1:open-gop=0:scenecut=0:log-level=error", 0);
  }
  if (avcodec_open2(context, codec, &parameters) < 0) avcodec_free_context(&context);
  av_dict_free(&parameters);
  return context;
}

class Encoder {
 public:
  ~Encoder() {
    av_packet_free(&packet);
    av_frame_free(&frame_);
    avcodec_free_context(&context_);
    sws_freeContext(scale_);
  }

  bool Open(const Options& options) {
    if (!screen_.Open()) return false;
    context_ = OpenEncoder(options, true);
    if (!context_) context_ = OpenEncoder(options, false);
    if (!context_ || !frame_ || !packet) return false;
    frame_->width = options.width;
    frame_->height = options.height;
    frame_->format = context_->pix_fmt;
#ifdef PSH_HAS_LIBYUV
    if (screen_.width == options.width && screen_.height == options.height) {
      return av_frame_get_buffer(frame_, 32) >= 0;
    }
#endif
    scale_ = sws_getContext(screen_.width, screen_.height, AV_PIX_FMT_BGRA,
                            options.width, options.height, context_->pix_fmt,
                            SWS_FAST_BILINEAR, nullptr, nullptr, nullptr);
    return scale_ && av_frame_get_buffer(frame_, 32) >= 0;
  }

  bool Submit(bool keyframe) {
    const auto timestamp = g_get_monotonic_time();
    if (!screen_.Read()) return false;
    // Send a heartbeat once a second even on a completely idle desktop.
    if (!keyframe && frame_->pts != AV_NOPTS_VALUE && timestamp - frame_->pts < G_USEC_PER_SEC &&
        screen_.Unchanged()) return true;
    if (av_frame_make_writable(frame_) < 0) return false;
    if (!Convert()) return false;
    frame_->pts = timestamp;
    frame_->pict_type = keyframe ? AV_PICTURE_TYPE_I : AV_PICTURE_TYPE_NONE;
    return avcodec_send_frame(context_, frame_) >= 0;
  }

  int Receive() { return avcodec_receive_packet(context_, packet); }

  AVPacket* packet = av_packet_alloc();

 private:
  bool Convert() {
#ifdef PSH_HAS_LIBYUV
    // X11 stores each little-endian ARGB word in BGRA byte order.
    if (!scale_) {
      return libyuv::ARGBToI420(screen_.Data(), screen_.width * 4,
                                frame_->data[0], frame_->linesize[0],
                                frame_->data[1], frame_->linesize[1],
                                frame_->data[2], frame_->linesize[2],
                                screen_.width, screen_.height) == 0;
    }
#endif
    const uint8_t* source[] = {screen_.Data()};
    const int stride[] = {screen_.width * 4};
    return sws_scale(scale_, source, stride, 0, screen_.height, frame_->data,
                     frame_->linesize) == frame_->height;
  }

  ScreenImage screen_;
  AVCodecContext* context_ = nullptr;
  AVFrame* frame_ = av_frame_alloc();
  SwsContext* scale_ = nullptr;
};

// The worker owns X11 and FFmpeg. Only GTK callbacks access Flutter channels.
struct Session {
  Options options;
  FlEventChannel* events;
  FlMethodCall* start;
  std::vector<FlMethodCall*> stops;
  bool finished = false;
  std::atomic<bool> cancelled{false};
  std::atomic<bool> force_keyframe{true};
  std::mutex mutex;
  std::condition_variable ready;
  bool pending = false;
  AVPacket* packet = av_packet_alloc();

  ~Session() { av_packet_free(&packet); }

  void Cancel() {
    std::lock_guard<std::mutex> lock(mutex);
    cancelled = true;
    ready.notify_one();
  }

  static Session* From(GTask* task) {
    return static_cast<std::shared_ptr<Session>*>(g_task_get_task_data(task))->get();
  }

  static gboolean Deliver(gpointer data) {
    auto* session = From(G_TASK(data));
    if (session->cancelled || session->finished) return G_SOURCE_REMOVE;
    if (session->start) {
      fl_method_call_respond_success(session->start, nullptr, nullptr);
      g_clear_object(&session->start);
    }
    const auto* packet = session->packet;
    g_autoptr(FlValue) event = fl_value_new_map();
    fl_value_set_string_take(event, "data", fl_value_new_uint8_list(packet->data, packet->size));
    fl_value_set_string_take(event, "timestampUs", fl_value_new_int(packet->pts));
    fl_value_set_string_take(event, "keyFrame", fl_value_new_bool((packet->flags & AV_PKT_FLAG_KEY) != 0));
    if (!fl_event_channel_send(session->events, event, nullptr, nullptr)) {
      session->force_keyframe = true;
    }
    std::lock_guard<std::mutex> lock(session->mutex);
    av_packet_unref(session->packet);
    session->pending = false;
    session->ready.notify_one();
    return G_SOURCE_REMOVE;
  }

  void Run(GTask* task) {
    Encoder encoder;
    if (!packet || !encoder.Open(options)) return;
    const auto interval = G_USEC_PER_SEC / options.fps;
    auto next = g_get_monotonic_time();
    while (!cancelled) {
      const auto now = g_get_monotonic_time();
      if (now < next) {
        g_usleep(std::min<gint64>(next - now, 10000));
        continue;
      }
      // Skip missed capture slots to keep the stream current.
      next = std::max(next + interval, now);
      if (!encoder.Submit(force_keyframe.exchange(false))) return;
      while (!cancelled) {
        const int result = encoder.Receive();
        if (result == AVERROR(EAGAIN)) break;
        if (result < 0 || encoder.packet->pts == AV_NOPTS_VALUE || encoder.packet->size <= 0) return;
        // Encode alongside GTK delivery, but keep at most one outstanding event.
        std::unique_lock<std::mutex> lock(mutex);
        ready.wait(lock, [this] { return !pending || cancelled; });
        if (cancelled) return;
        av_packet_move_ref(packet, encoder.packet);
        pending = true;
        g_idle_add_full(G_PRIORITY_DEFAULT, Deliver, g_object_ref(task), g_object_unref);
      }
    }
  }

  static void Finished(GObject*, GAsyncResult* result, gpointer) {
    auto* session = From(G_TASK(result));
    session->finished = true;
    if (session->start) {
      fl_method_call_respond_error(session->start, "linux_native_hevc_start",
                                   "Could not start HEVC capture.", nullptr, nullptr);
      g_clear_object(&session->start);
    } else if (!session->cancelled) {
      fl_event_channel_send_error(session->events, "linux_native_hevc_capture",
                                  "HEVC capture interrupted.", nullptr, nullptr, nullptr);
    }
    for (auto* stop : session->stops) {
      fl_method_call_respond_success(stop, nullptr, nullptr);
      g_object_unref(stop);
    }
    session->stops.clear();
  }
};

// A registered software encoder is usable without a GPU. A hardware-only
// installation needs an actual device probe before advertising HEVC.
void CheckSupport(FlMethodCall* call) {
  g_autoptr(GTask) task = g_task_new(
      call, nullptr,
      [](GObject* source, GAsyncResult* result, gpointer) {
        g_autoptr(FlValue) supported = fl_value_new_bool(g_task_propagate_boolean(G_TASK(result), nullptr));
        fl_method_call_respond_success(FL_METHOD_CALL(source), supported, nullptr);
      },
      nullptr);
  g_task_run_in_thread(task, [](GTask* task, gpointer, gpointer, GCancellable*) {
    bool supported = avcodec_find_encoder_by_name("libx265") != nullptr;
    if (!supported) {
      auto* probe = OpenEncoder({1280, 720, 60, 8000000}, true);
      supported = probe != nullptr;
      avcodec_free_context(&probe);
    }
    ScreenImage screen;
    g_task_return_boolean(task, supported && screen.Open());
  });
}

struct Channels {
  FlEventChannel* events = nullptr;
  std::shared_ptr<Session> session;

  void Start(FlMethodCall* call) {
    Options options;
    if (!options.Read(fl_method_call_get_args(call))) {
      fl_method_call_respond_error(call, "linux_native_hevc_arguments", "Invalid HEVC settings.", nullptr, nullptr);
      return;
    }
    if (!events || (session && !session->finished)) {
      fl_method_call_respond_error(call, "linux_native_hevc_busy", "HEVC stream is unavailable.", nullptr, nullptr);
      return;
    }
    session = std::make_shared<Session>();
    session->options = options;
    session->events = events;
    session->start = FL_METHOD_CALL(g_object_ref(call));
    g_autoptr(GTask) task = g_task_new(nullptr, nullptr, Session::Finished, nullptr);
    g_task_set_task_data(task, new std::shared_ptr<Session>(session),
                         [](gpointer data) { delete static_cast<std::shared_ptr<Session>*>(data); });
    g_task_run_in_thread(task, [](GTask* task, gpointer, gpointer, GCancellable*) {
      Session::From(task)->Run(task);
      g_task_return_boolean(task, true);
    });
  }

  void Handle(FlMethodCall* call) {
    const char* name = fl_method_call_get_name(call);
    if (strcmp(name, "supportsNativeHevcCapture") == 0) return CheckSupport(call);
    if (strcmp(name, "startNativeHevcCapture") == 0) return Start(call);
    g_autoptr(FlValue) result = nullptr;
    if (strcmp(name, "nativeHevcClockUs") == 0) {
      result = fl_value_new_int(g_get_monotonic_time());
    } else if (strcmp(name, "requestNativeHevcKeyframe") == 0) {
      if (session) session->force_keyframe = true;
    } else if (strcmp(name, "stopNativeHevcCapture") == 0) {
      if (session && !session->finished) {
        session->Cancel();
        session->stops.push_back(FL_METHOD_CALL(g_object_ref(call)));
        return;
      }
    } else {
      fl_method_call_respond_not_implemented(call, nullptr);
      return;
    }
    fl_method_call_respond_success(call, result, nullptr);
  }

  void Cancel() {
    events = nullptr;
    if (session) session->Cancel();
  }
};

using ChannelRef = std::shared_ptr<Channels>;

void Detach(gpointer data) {
  auto* channels = static_cast<ChannelRef*>(data);
  (*channels)->Cancel();
  delete channels;
}
}  // namespace

void RegisterHevcCapture(FlBinaryMessenger* messenger) {
  auto channels = std::make_shared<Channels>();
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) methods = fl_method_channel_new(
      messenger, "punk_stream_hopper/linux/hevc_capture", FL_METHOD_CODEC(codec));
  g_autoptr(FlEventChannel) events = fl_event_channel_new(
      messenger, "punk_stream_hopper/linux/hevc_frames", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      methods,
      [](FlMethodChannel*, FlMethodCall* call, gpointer data) {
        (*static_cast<ChannelRef*>(data))->Handle(call);
      },
      new ChannelRef(channels), Detach);
  fl_event_channel_set_stream_handlers(
      events,
      [](FlEventChannel* channel, FlValue*, gpointer data) -> FlMethodErrorResponse* {
        (*static_cast<ChannelRef*>(data))->events = channel;
        return nullptr;
      },
      [](FlEventChannel*, FlValue*, gpointer data) -> FlMethodErrorResponse* {
        (*static_cast<ChannelRef*>(data))->Cancel();
        return nullptr;
      },
      new ChannelRef(channels), Detach);
}
