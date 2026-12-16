#include "desktop_controls.h"

#include <cmath>
#include <cstring>

#include <gdk/gdkx.h>
#include <pulse/pulseaudio.h>
#include <X11/extensions/XTest.h>

namespace {
constexpr double kWheelStep = 120.0;

FlValue* Field(FlValue* args, const char* name, FlValueType type) {
  if (!args || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) return nullptr;
  FlValue* value = fl_value_lookup_string(args, name);
  return value && fl_value_get_type(value) == type ? value : nullptr;
}

void Reject(FlMethodCall* call, const char* code) {
  fl_method_call_respond_error(call, code, nullptr, nullptr, nullptr);
}

// Connecting a datagram socket asks the kernel to select the outgoing
// interface without sending a packet or opening a second signaling stream.
void RouteSource(FlMethodCall* call, FlValue* args) {
  auto* host = Field(args, "host", FL_VALUE_TYPE_STRING);
  auto* port = Field(args, "port", FL_VALUE_TYPE_INT);
  if (!host || !port || fl_value_get_int(port) <= 0 ||
      fl_value_get_int(port) > 65535) {
    return Reject(call, "linux_route");
  }
  g_autoptr(GInetAddress) ip = g_inet_address_new_from_string(fl_value_get_string(host));
  if (!ip || g_inet_address_get_family(ip) != G_SOCKET_FAMILY_IPV4) {
    return Reject(call, "linux_route");
  }
  g_autoptr(GSocketAddress) peer = g_inet_socket_address_new(ip, fl_value_get_int(port));
  g_autoptr(GSocket) socket = g_socket_new(
      G_SOCKET_FAMILY_IPV4, G_SOCKET_TYPE_DATAGRAM, G_SOCKET_PROTOCOL_UDP, nullptr);
  if (!socket || !g_socket_connect(socket, peer, nullptr, nullptr)) {
    return Reject(call, "linux_route");
  }
  g_autoptr(GSocketAddress) local = g_socket_get_local_address(socket, nullptr);
  if (!G_IS_INET_SOCKET_ADDRESS(local)) return Reject(call, "linux_route");
  g_autofree char* address = g_inet_address_to_string(
      g_inet_socket_address_get_address(G_INET_SOCKET_ADDRESS(local)));
  g_autoptr(FlValue) result = fl_value_new_string(address);
  fl_method_call_respond_success(call, result, nullptr);
}

// WebRTC initializes PulseAudio even for a video-only session.
bool CanConnectToAudioServer(pa_mainloop* loop, pa_context* context) {
  const auto deadline = g_get_monotonic_time() + 2 * G_USEC_PER_SEC;
  if (pa_context_connect(context, nullptr, PA_CONTEXT_NOAUTOSPAWN, nullptr) < 0) {
    return false;
  }
  while (PA_CONTEXT_IS_GOOD(pa_context_get_state(context))) {
    if (pa_context_get_state(context) == PA_CONTEXT_READY) return true;
    const auto remaining = deadline - g_get_monotonic_time();
    if (remaining <= 0 || pa_mainloop_prepare(loop, remaining) < 0 ||
        pa_mainloop_poll(loop) < 0 || pa_mainloop_dispatch(loop) < 0) {
      return false;
    }
  }
  return false;
}

void ProbeAudioServer(GTask* task, gpointer, gpointer, GCancellable*) {
  auto* loop = pa_mainloop_new();
  auto* context = loop ? pa_context_new(pa_mainloop_get_api(loop), "PSH") : nullptr;
  const bool ready = context && CanConnectToAudioServer(loop, context);
  if (context) {
    pa_context_disconnect(context);
    pa_context_unref(context);
  }
  if (loop) pa_mainloop_free(loop);
  g_task_return_boolean(task, ready);
}

void CheckAudioServer(FlMethodCall* call) {
  g_autoptr(GTask) task = g_task_new(
      call, nullptr,
      [](GObject* source, GAsyncResult* result, gpointer) {
        auto* pending = FL_METHOD_CALL(source);
        if (!g_task_propagate_boolean(G_TASK(result), nullptr)) {
          return Reject(pending, "linux_audio_server");
        }
        fl_method_call_respond_success(pending, nullptr, nullptr);
      },
      nullptr);
  g_task_run_in_thread(task, ProbeAudioServer);
}
}  // namespace

DesktopControls::DesktopControls(GtkWindow* window)
    : window_(window), display_(gtk_widget_get_display(GTK_WIDGET(window))) {
  g_object_ref(display_);
  g_object_add_weak_pointer(G_OBJECT(window_), reinterpret_cast<gpointer*>(&window_));
}

DesktopControls::~DesktopControls() {
  ReleaseAll();
  g_clear_object(&target_);
  g_object_unref(display_);
  if (window_) {
    g_object_remove_weak_pointer(G_OBJECT(window_), reinterpret_cast<gpointer*>(&window_));
  }
}

void DesktopControls::Register(FlView* view, GtkWindow* window) {
  auto* messenger = fl_engine_get_binary_messenger(fl_view_get_engine(view));
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel = fl_method_channel_new(
      messenger, "punk_stream_hopper/linux", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      channel,
      [](FlMethodChannel*, FlMethodCall* call, gpointer data) {
        static_cast<DesktopControls*>(data)->Handle(call);
      },
      new DesktopControls(window),
      [](gpointer data) { delete static_cast<DesktopControls*>(data); });
}

void DesktopControls::Handle(FlMethodCall* call) {
  const char* name = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  if (strcmp(name, "setFullscreen") == 0) {
    if (!window_ || !args || fl_value_get_type(args) != FL_VALUE_TYPE_BOOL) {
      return Reject(call, "linux_window");
    }
    if (fl_value_get_bool(args)) {
      gtk_window_fullscreen(window_);
    } else {
      gtk_window_unfullscreen(window_);
    }
  } else if (strcmp(name, "viewerDisplay") == 0) {
    // Viewer geometry is available on Wayland as well as X11, independently
    // of the host capture target and Flutter's display ID.
    auto* surface = window_ ? gtk_widget_get_window(GTK_WIDGET(window_)) : nullptr;
    auto* monitor = surface && !gdk_display_is_closed(display_)
                        ? gdk_display_get_monitor_at_window(display_, surface)
                        : nullptr;
    if (monitor) {
      GdkRectangle rect;
      gdk_monitor_get_geometry(monitor, &rect);
      const int scale = gdk_monitor_get_scale_factor(monitor);
      const int hz = (gdk_monitor_get_refresh_rate(monitor) + 500) / 1000;
      g_autoptr(FlValue) result = fl_value_new_map();
      fl_value_set_string_take(result, "width", fl_value_new_int(rect.width * scale));
      fl_value_set_string_take(result, "height", fl_value_new_int(rect.height * scale));
      fl_value_set_string_take(result, "refreshRate", fl_value_new_int(hz));
      fl_method_call_respond_success(call, result, nullptr);
      return;
    }
  } else if (strcmp(name, "checkAudioServer") == 0) {
    return CheckAudioServer(call);
  } else if (strcmp(name, "routeSource") == 0) {
    return RouteSource(call, args);
  } else if (strcmp(name, "prepareHosting") == 0) {
    return Prepare(call, false);
  } else if (strcmp(name, "pinInputTarget") == 0) {
    return Prepare(call, true);
  } else if (strcmp(name, "clearInputTarget") == 0) {
    ReleaseAll();
    g_clear_object(&target_);
  } else if (strcmp(name, "releaseAll") == 0) {
    ReleaseAll();
  } else {
    if (!MatchesTarget()) {
      ReleaseAll();
      g_clear_object(&target_);
      return Reject(call, "linux_host_display");
    }
    bool ok;
    if (strcmp(name, "move") == 0) {
      ok = Move(args);
    } else if (strcmp(name, "button") == 0) {
      ok = ChangeButton(args);
    } else if (strcmp(name, "key") == 0) {
      ok = ChangeKey(args);
    } else if (strcmp(name, "scroll") == 0) {
      ok = Scroll(args);
    } else {
      fl_method_call_respond_not_implemented(call, nullptr);
      return;
    }
    gdk_display_flush(display_);
    if (!ok) return Reject(call, "linux_input");
  }
  fl_method_call_respond_success(call, nullptr, nullptr);
}

void DesktopControls::Prepare(FlMethodCall* call, bool pin) {
  // Xwayland exposes only part of the desktop, so it cannot safely host input.
  if (!GDK_IS_X11_DISPLAY(display_) || g_getenv("WAYLAND_DISPLAY") ||
      g_strcmp0(g_getenv("XDG_SESSION_TYPE"), "wayland") == 0) {
    return Reject(call, "linux_host_x11");
  }
  Display* x11 = GDK_DISPLAY_XDISPLAY(display_);
  int event, error, major, minor;
  if (!XTestQueryExtension(x11, &event, &error, &major, &minor)) {
    return Reject(call, "linux_host_x11");
  }
  if (gdk_display_get_n_monitors(display_) != 1 || ScreenCount(x11) != 1) {
    return Reject(call, "linux_host_display");
  }
  if (!pin) {
    fl_method_call_respond_success(call, nullptr, nullptr);
    return;
  }
  ReleaseAll();
  g_set_object(&target_, gdk_display_get_monitor(display_, 0));
  width_ = DisplayWidth(x11, DefaultScreen(x11));
  height_ = DisplayHeight(x11, DefaultScreen(x11));
  if (!MatchesTarget()) {
    g_clear_object(&target_);
    return Reject(call, "linux_host_display");
  }
  g_autoptr(FlValue) size = fl_value_new_map();
  fl_value_set_string_take(size, "width", fl_value_new_int(width_));
  fl_value_set_string_take(size, "height", fl_value_new_int(height_));
  fl_method_call_respond_success(call, size, nullptr);
}

bool DesktopControls::MatchesTarget() const {
  if (!window_ || !target_ || gdk_display_get_n_monitors(display_) != 1 ||
      gdk_display_get_monitor(display_, 0) != target_) {
    return false;
  }
  GdkRectangle rect;
  gdk_monitor_get_geometry(target_, &rect);
  const int scale = gdk_monitor_get_scale_factor(target_);
  return rect.x == 0 && rect.y == 0 && width_ > 0 && height_ > 0 &&
         rect.width * scale == width_ && rect.height * scale == height_;
}

bool DesktopControls::Move(FlValue* args) {
  FlValue* x = Field(args, "x", FL_VALUE_TYPE_FLOAT);
  FlValue* y = Field(args, "y", FL_VALUE_TYPE_FLOAT);
  if (!x || !y) return false;
  const double u = fl_value_get_float(x);
  const double v = fl_value_get_float(y);
  if (!(u >= 0 && u <= 1 && v >= 0 && v <= 1)) return false;
  Display* x11 = GDK_DISPLAY_XDISPLAY(display_);
  return XTestFakeMotionEvent(x11, DefaultScreen(x11),
                              std::lround(u * (width_ - 1)),
                              std::lround(v * (height_ - 1)), CurrentTime);
}

bool DesktopControls::ChangeButton(FlValue* args) {
  FlValue* id = Field(args, "button", FL_VALUE_TYPE_INT);
  FlValue* pressed = Field(args, "pressed", FL_VALUE_TYPE_BOOL);
  if (!id || !pressed) return false;
  const auto button = fl_value_get_int(id);
  if (button != 1 && button != 2 && button != 3 && button != 8 && button != 9) {
    return false;
  }
  const bool down = fl_value_get_bool(pressed);
  const bool held = buttons_.count(button) != 0;
  if (held == down) return true;
  if (!Move(args) || !XTestFakeButtonEvent(GDK_DISPLAY_XDISPLAY(display_),
                                           button, down, CurrentTime)) {
    return false;
  }
  if (down) {
    buttons_.insert(button);
  } else {
    buttons_.erase(button);
  }
  return true;
}

bool DesktopControls::ChangeKey(FlValue* args) {
  FlValue* code = Field(args, "code", FL_VALUE_TYPE_INT);
  FlValue* pressed = Field(args, "pressed", FL_VALUE_TYPE_BOOL);
  if (!code || !pressed) return false;
  const auto key = fl_value_get_int(code);
  if (key < 8 || key > 255) return false;
  const bool down = fl_value_get_bool(pressed);
  if (!down && keys_.count(key) == 0) return true;
  if (!XTestFakeKeyEvent(GDK_DISPLAY_XDISPLAY(display_), key, down, CurrentTime)) {
    return false;
  }
  if (down) {
    keys_.insert(key);
  } else {
    keys_.erase(key);
  }
  return true;
}

bool DesktopControls::Scroll(FlValue* args) {
  FlValue* dx = Field(args, "dx", FL_VALUE_TYPE_FLOAT);
  FlValue* dy = Field(args, "dy", FL_VALUE_TYPE_FLOAT);
  if (!dx || !dy) return false;
  const double x = fl_value_get_float(dx);
  const double y = fl_value_get_float(dy);
  if (!(std::abs(x) <= 3000 && std::abs(y) <= 3000)) return false;
  horizontal_ += x;
  vertical_ += y;
  return ScrollAxis(horizontal_, 6, 7) && ScrollAxis(vertical_, 4, 5);
}

bool DesktopControls::ScrollAxis(double& remaining, int negative, int positive) {
  Display* x11 = GDK_DISPLAY_XDISPLAY(display_);
  while (std::abs(remaining) >= kWheelStep) {
    const int button = remaining > 0 ? positive : negative;
    if (!XTestFakeButtonEvent(x11, button, True, CurrentTime) ||
        !XTestFakeButtonEvent(x11, button, False, CurrentTime)) {
      return false;
    }
    remaining -= std::copysign(kWheelStep, remaining);
  }
  return true;
}

void DesktopControls::ReleaseAll() {
  if (!target_ || gdk_display_is_closed(display_)) return;
  Display* x11 = GDK_DISPLAY_XDISPLAY(display_);
  for (int key : keys_) XTestFakeKeyEvent(x11, key, False, CurrentTime);
  for (int button : buttons_) XTestFakeButtonEvent(x11, button, False, CurrentTime);
  XFlush(x11);
  keys_.clear();
  buttons_.clear();
  horizontal_ = vertical_ = 0;
}
