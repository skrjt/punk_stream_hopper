import Cocoa
import FlutterMacOS

/// Hosts the Flutter view and connects it to the desktop channels.
class MainFlutterWindow: NSWindow {
  /// Scoped to this signed-in app. It grants no permissions and cannot
  /// survive logout, Cmd-Q, or a crash.
  private var hostActivity: NSObjectProtocol?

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

  /// Keep the same engine, pairing state and network listener in the Dock.
  /// Explicitly quitting still follows the normal Flutter shutdown path.
  override func performClose(_ sender: Any?) {
    guard hostActivity == nil else {
      NSApp.hide(sender)
      return
    }
    super.performClose(sender)
  }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    DesktopChannels.register(with: flutterViewController.registrar(forPlugin: "DesktopChannels"))
    NativeHevcDecoder.register(with: flutterViewController.registrar(forPlugin: "NativeHevcDecoder"))

    super.awakeFromNib()
  }
}
