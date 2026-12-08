import Cocoa
import FlutterMacOS
import punk_macos

@main
class AppDelegate: FlutterAppDelegate {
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
