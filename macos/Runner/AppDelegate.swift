import Cocoa
import FlutterMacOS

/// Launches the application or the virtual display helper.
@main
class AppDelegate: FlutterAppDelegate {
  /// Handles helper requests before starting AppKit.
  static func main() {
    if PunkVirtualDisplayHelper.runIfRequested() { return }
    _ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
