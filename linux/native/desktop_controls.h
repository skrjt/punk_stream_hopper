#ifndef PSH_LINUX_DESKTOP_CONTROLS_H_
#define PSH_LINUX_DESKTOP_CONTROLS_H_

#include <flutter_linux/flutter_linux.h>

#include <set>

// The Flutter messenger owns one set of controls per GTK window.
class DesktopControls {
 public:
  static void Register(FlView* view, GtkWindow* window);
  ~DesktopControls();

 private:
  explicit DesktopControls(GtkWindow* window);
  void Handle(FlMethodCall* call);
  void Prepare(FlMethodCall* call, bool pin);
  bool MatchesTarget() const;
  bool Move(FlValue* args);
  bool ChangeButton(FlValue* args);
  bool ChangeKey(FlValue* args);
  bool Scroll(FlValue* args);
  bool ScrollAxis(double& remaining, int negative, int positive);
  void ReleaseAll();

  GtkWindow* window_;
  GdkDisplay* display_;
  GdkMonitor* target_ = nullptr;
  int width_ = 0;
  int height_ = 0;
  double horizontal_ = 0;
  double vertical_ = 0;
  std::set<int> keys_;
  std::set<int> buttons_;
};

#endif  // PSH_LINUX_DESKTOP_CONTROLS_H_
