// A repeatable 200 Hz motion source for PSH tests on an isolated X11 display.
#define _POSIX_C_SOURCE 200809L
#include <X11/Xlib.h>
#include <stdint.h>
#include <stdio.h>
#include <time.h>

static int64_t monotonic_us(void) {
  struct timespec now;
  clock_gettime(CLOCK_MONOTONIC, &now);
  return (int64_t)now.tv_sec * 1000000 + now.tv_nsec / 1000;
}

int main(void) {
  Display* display = XOpenDisplay(NULL);
  if (!display) return 1;
  const int screen = DefaultScreen(display);
  const int width = DisplayWidth(display, screen);
  const int height = DisplayHeight(display, screen);
  const int block = 128;
  if (width <= block) {
    XCloseDisplay(display);
    return 1;
  }
  Window window = XCreateSimpleWindow(display, RootWindow(display, screen),
                                      0, 0, width, height, 0, 0, 0);
  GC paint = XCreateGC(display, window, 0, NULL);
  XMapRaised(display, window);
  const unsigned long colors[] = {0x3fdbbe, 0xffca43, 0xe9f1fe};
  const int64_t start = monotonic_us();
  for (int frame = 0; frame < 14000; ++frame) {
    const int64_t next = start + frame * 5000;
    struct timespec target = {next / 1000000, next % 1000000 * 1000};
    clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &target, NULL);
    XSetForeground(display, paint, 0x1c2a3a);
    XFillRectangle(display, window, paint, 0, 0, width, height);
    for (int row = 0; row < 3; ++row) {
      const int x = frame * (row + 1) % (width - block);
      XSetForeground(display, paint, colors[row]);
      XFillRectangle(display, window, paint, x, height * (2 * row + 1) / 7,
                     block, height / 8);
    }
    XSync(display, False);
    if ((frame + 1) % 1000 == 0) {
      const double elapsed = (monotonic_us() - start) / 1e6;
      fprintf(stderr, "%.1f updates/s\n", (frame + 1) / elapsed);
    }
  }
  XFreeGC(display, paint);
  XDestroyWindow(display, window);
  XCloseDisplay(display);
  return 0;
}
