import Cocoa
import FlutterMacOS

/// Hosts the Flutter view and connects it to the desktop channels.
class MainFlutterWindow: NSWindow {
  /// Scoped to this signed-in app. It grants no permissions and cannot
  /// survive logout, Cmd-Q, or a crash.
  private var hostActivity: NSObjectProtocol?

  private var windowChannel: FlutterMethodChannel?
  private var closePromptPending = false

  func setHostActivity(_ enabled: Bool) {
    if enabled && hostActivity == nil {
      hostActivity = ProcessInfo.processInfo.beginActivity(
        options: [.userInitiated, .idleSystemSleepDisabled],
        reason: "PSH is accepting remote desktop connections")
    } else if !enabled, let activity = hostActivity {
      ProcessInfo.processInfo.endActivity(activity)
      hostActivity = nil
    }
  }

  /// AppKit asks the window for both the close button and the Close menu item.
  /// Explicit application termination follows the normal Flutter shutdown path.
  @objc func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard let activity = hostActivity, let windowChannel else { return true }
    guard !closePromptPending else { return false }
    closePromptPending = true
    windowChannel.invokeMethod("confirmHostClose", arguments: nil) { [weak self] reply in
      guard let self else { return }
      self.closePromptPending = false
      guard self.hostActivity === activity, let action = reply as? String else { return }
      switch action {
      case "hide": NSApp.hide(nil)
      case "quit": NSApp.terminate(nil)
      default: break
      }
    }
    return false
  }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    let desktop = flutterViewController.registrar(forPlugin: "DesktopChannels")
    windowChannel = FlutterMethodChannel(
      name: "punk_stream_hopper/macos/window", binaryMessenger: desktop.messenger)
    DesktopChannels.register(with: desktop)
    NativeHevcDecoder.register(with: flutterViewController.registrar(forPlugin: "NativeHevcDecoder"))

    super.awakeFromNib()
  }
}
