import Cocoa
import FlutterMacOS

/// Hosts the Flutter view and connects it to the desktop channels.
class MainFlutterWindow: NSWindow {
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
