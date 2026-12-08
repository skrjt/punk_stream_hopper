import AppKit
import CoreGraphics
import FlutterMacOS
import ScreenCaptureKit

public final class PunkMacosPlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
  private struct VirtualHost {
    let process: VirtualDisplayProcess
    let id: CGDirectDisplayID
    let width: Int
    let height: Int
  }

  private weak var view: NSView?
  private let input = DesktopInput()
  private var virtualHost: VirtualHost?
  private var targetEvents: FlutterEventSink?
  private let hostDisplayPreference = "hostDisplayPreference"
  private let trustQueue = DispatchQueue(label: "dev.punk.punkStreamHopper.trust")

  private override init() {
    super.init()
    NotificationCenter.default.addObserver(
      self, selector: #selector(screenParametersChanged),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(applicationWillTerminate),
      name: NSApplication.willTerminateNotification, object: nil)
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "punk_stream_hopper/macos", binaryMessenger: registrar.messenger)
    let plugin = PunkMacosPlugin()
    plugin.view = registrar.view
    registrar.addMethodCallDelegate(plugin, channel: channel)
    let events = FlutterEventChannel(
      name: "punk_stream_hopper/macos/target", binaryMessenger: registrar.messenger)
    events.setStreamHandler(plugin)
  }

  public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    NotificationCenter.default.removeObserver(self)
    targetEvents = nil
    stopHostingDisplay()
  }

  public func onListen(
    withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    targetEvents = events
    return nil
  }

  public func onCancel(withArguments arguments: Any?) -> FlutterError? {
    targetEvents = nil
    return nil
  }

  @objc private func screenParametersChanged(_ notification: Notification) {
    if input.hasTarget && !input.targetIsCurrent {
      input.clearTarget()
      targetEvents?("targetLost")
    }
  }

  @objc private func applicationWillTerminate(_ notification: Notification) {
    stopHostingDisplay()
  }

  private func stopHostingDisplay() {
    input.clearTarget()
    virtualHost?.process.stop()
    virtualHost = nil
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let values = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "preferredHostDisplay":
      result(UserDefaults.standard.string(forKey: hostDisplayPreference))
    case "rememberHostDisplay":
      guard let selection = values["selection"] as? String,
        ["primary", "virtual"].contains(selection)
      else {
        result(hostError("display", "Неизвестный режим дисплея."))
        return
      }
      UserDefaults.standard.set(selection, forKey: hostDisplayPreference)
      result(nil)
    case "protectTrustState", "unprotectTrustState":
      transformTrustState(
        values: values, protecting: call.method == "protectTrustState", result: result
      )
    case "prepareHosting", "pinInputTarget":
      let preparing = call.method == "prepareHosting"
      if let error = permissions(prompt: preparing) {
        result(error)
        return
      }
      guard #available(macOS 13.0, *) else {
        result(hostError("system", "Для захвата экрана требуется macOS 13 или новее."))
        return
      }
      Task { @MainActor in
        if preparing {
          if values["virtual"] as? Bool == true {
            // The viewer's authenticated offer supplies the requested resolution.
            result(nil)
          } else if await captureTarget(virtual: nil) != nil {
            result(nil)
          } else {
            result(hostError("display", displayError(virtual: false)))
          }
          return
        }

        let virtual = !values.isEmpty
        let configured: VirtualHost?
        if virtual {
          guard let width = values["width"] as? Int, let height = values["height"] as? Int,
            (2...3840).contains(width), (2...2160).contains(height),
            let display = await configureDisplay(width: width, height: height)
          else {
            result(hostError("virtual_display", displayError(virtual: true)))
            return
          }
          configured = display
        } else {
          configured = nil
        }
        if let capture = await captureTarget(virtual: configured) {
          input.pin(capture.target)
          result([
            "sourceId": String(capture.target.id),
            "width": capture.width,
            "height": capture.height,
          ])
        } else {
          result(hostError("display", displayError(virtual: virtual)))
        }
      }
    case "releaseHostingDisplay":
      Task { @MainActor in
        let previous = virtualHost
        stopHostingDisplay()
        await previous?.process.close()
        result(nil)
      }
    case "clearInputTarget":
      input.clearTarget()
      result(nil)
    case "releaseAll":
      input.releaseAll()
      result(nil)
    case "move", "button", "scroll", "key":
      guard input.targetIsCurrent && CGPreflightPostEventAccess() else {
        input.clearTarget()
        result(hostError("input", "Дисплей изменился или доступ к управлению отозван."))
        return
      }
      result(applyInput(call.method, values: values))
    case "setFullscreen":
      guard let window = view?.window, let enabled = values["enabled"] as? Bool else {
        result(FlutterError(code: "macos_window", message: "Окно недоступно.", details: nil))
        return
      }
      if window.styleMask.contains(.fullScreen) != enabled {
        window.toggleFullScreen(nil)
      }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func transformTrustState(
    values: [String: Any], protecting: Bool, result: @escaping FlutterResult
  ) {
    guard let scope = values["scope"] as? String,
      let data = values["data"] as? FlutterStandardTypedData,
      data.type == .uInt8
    else {
      result(FlutterError(
        code: "macos_trust_state", message: "Некорректные данные доверия.", details: nil))
      return
    }

    trustQueue.async {
      let output: Any
      do {
        let transformed = try protecting
          ? TrustProtection.protect(scope: scope, data: data.data)
          : TrustProtection.unprotect(scope: scope, data: data.data)
        output = FlutterStandardTypedData(bytes: transformed)
      } catch TrustProtection.Failure.keychain(let status) {
        output = FlutterError(
          code: "macos_trust_keychain",
          message: "Связка ключей не предоставила ключ доверия.",
          details: Int(status))
      } catch {
        output = FlutterError(
          code: "macos_trust_state",
          message: "Не удалось защитить или проверить данные доверия.", details: nil)
      }
      DispatchQueue.main.async { result(output) }
    }
  }

  @available(macOS 13.0, *)
  @MainActor
  private func configureDisplay(width: Int, height: Int) async -> VirtualHost? {
    let modes = [(1920, 1080), (2560, 1440), (3840, 2160)]
    guard let index = modes.firstIndex(where: { $0.0 >= width && $0.1 >= height })
    else { return nil }
    let previous = virtualHost
    stopHostingDisplay()
    await previous?.process.close()

    for (pixelWidth, pixelHeight) in modes[...index].reversed() {
      do {
        let process = try VirtualDisplayProcess(width: pixelWidth, height: pixelHeight)
        if let id = try await process.displayID() {
          let configured = VirtualHost(
            process: process, id: id, width: pixelWidth, height: pixelHeight)
          for _ in 0..<12 {
            if await captureTarget(virtual: configured) != nil {
              virtualHost = configured
              NSLog("Punk virtual display ready: id=%u %dx%d", id, pixelWidth, pixelHeight)
              return configured
            }
            try await Task.sleep(nanoseconds: 100_000_000)
          }
        }
        await process.close()
      } catch {
        NSLog("Punk virtual display: %@", error.localizedDescription)
      }
    }
    return nil
  }

  @available(macOS 13.0, *)
  @MainActor
  private func captureTarget(virtual: VirtualHost?) async -> (
    target: DisplayTarget, width: Int, height: Int
  )? {
    do {
      let content = try await SCShareableContent.current
      let id = virtual?.id ?? CGMainDisplayID()
      guard let screen = content.displays.first(where: { $0.displayID == id }),
        let target = DisplayTarget(id: id)
      else { return nil }
      let width = Int((Double(screen.width) * target.pixelScale).rounded())
      let height = Int((Double(screen.height) * target.pixelScale).rounded())
      if let virtual {
        // flutter_webrtc 1.7.0 рассчитывает разрешение ScreenCaptureKit через CGDisplayMode.
        guard let mode = CGDisplayCopyDisplayMode(id), mode.width > 0,
          width == virtual.width, height == virtual.height
        else { return nil }
      }
      return (target, width, height)
    } catch {
      NSLog("Punk display enumeration: %@", error.localizedDescription)
      return nil
    }
  }

  private func displayError(virtual: Bool) -> String {
    virtual
      ? "macOS не предоставила виртуальный дисплей в выбранном разрешении."
      : "Основной дисплей недоступен для захвата."
  }

  private func permissions(prompt: Bool) -> FlutterError? {
    if !CGPreflightScreenCaptureAccess() && !(prompt && CGRequestScreenCaptureAccess()) {
      return hostError(
        "screen_permission",
        "Разрешите запись экрана для Punk Stream Hopper в разделе "
          + "«Запись экрана и системного аудио». Затем перезапустите приложение "
          + "и снова включите приём."
      )
    }
    if !CGPreflightPostEventAccess() && !(prompt && CGRequestPostEventAccess()) {
      return hostError(
        "accessibility_permission",
        "Разрешите управление для Punk Stream Hopper в разделе «Универсальный доступ» "
          + "и снова включите приём."
      )
    }
    return nil
  }

  private func applyInput(_ method: String, values: [String: Any]) -> FlutterError? {
    switch method {
    case "move":
      if let x = coordinate(values["x"]), let y = coordinate(values["y"]) {
        input.move(x: x, y: y)
        return nil
      }
    case "button":
      if let x = coordinate(values["x"]), let y = coordinate(values["y"]),
        let mask = values["button"] as? Int, let button = MouseButton(rawValue: mask),
        let pressed = values["pressed"] as? Bool
      {
        input.button(button, pressed: pressed, x: x, y: y)
        return nil
      }
    case "scroll":
      if let dx = values["dx"] as? Double, let dy = values["dy"] as? Double,
        (-3000...3000).contains(dx), (-3000...3000).contains(dy)
      {
        input.scroll(dx: dx, dy: dy)
        return nil
      }
    case "key":
      if let usage = values["usage"] as? Int, let pressed = values["pressed"] as? Bool {
        input.key(usage: usage, pressed: pressed)
        return nil
      }
    default:
      break
    }
    return hostError("input", "Недопустимая команда ввода.")
  }

  private func coordinate(_ value: Any?) -> Double? {
    guard let number = value as? Double, (0...1).contains(number) else { return nil }
    return number
  }

  private func hostError(_ code: String, _ message: String) -> FlutterError {
    FlutterError(code: "macos_host_\(code)", message: message, details: nil)
  }
}
