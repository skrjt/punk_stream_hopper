import AppKit
import CoreGraphics
import FlutterMacOS
import IOKit.pwr_mgt
import ScreenCaptureKit
import SystemConfiguration

/// Exposes host display, input and trust operations to Flutter.
final class DesktopChannels: NSObject, FlutterPlugin, FlutterStreamHandler {
  /// Virtual display and its requested configuration.
  private struct VirtualHost {
    /// Helper that owns the display lifetime.
    let process: VirtualDisplayProcess

    /// Virtual display identifier.
    let id: CGDirectDisplayID

    /// Requested desktop width in pixels.
    let width: Int

    /// Requested desktop height in pixels.
    let height: Int

    /// Primary and mirror arrangement.
    let layout: VirtualDisplayLayout

    /// Requested refresh rate in hertz.
    let refreshRate: Int
  }

  /// Application view used for window operations.
  private weak var view: NSView?

  /// Input state associated with the selected display.
  private let input = DesktopInput()

  /// Whether a matching physical mode may be used for a benchmark.
  private let benchmarkExistingDisplay =
    ProcessInfo.processInfo.environment["PUNK_HEVC_BENCHMARK_EXISTING_DISPLAY"] == "1"

  /// Current virtual display lease.
  private var virtualHost: VirtualHost?

  /// macOS expires this activity using the user's normal display sleep timer.
  private var displayActivity: IOPMAssertionID = 0

  /// Listener for capture target changes.
  private var targetEvents: FlutterEventSink?

  /// Handler for encoded frame events.
  private var nativeHevcEvents: FlutterStreamHandler?

  /// Serial queue for protected trust data.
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

  /// Registers platform channels and system observers.
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "punk_stream_hopper/macos", binaryMessenger: registrar.messenger)
    let channels = DesktopChannels()
    channels.view = registrar.view
    registrar.addMethodCallDelegate(channels, channel: channel)
    let events = FlutterEventChannel(
      name: "punk_stream_hopper/macos/target", binaryMessenger: registrar.messenger)
    events.setStreamHandler(channels)
    if #available(macOS 13.0, *) {
      let nativeHevc = NativeHevcCaptureChannel()
      channels.nativeHevcEvents = nativeHevc
      let nativeFrames = FlutterEventChannel(
        name: "punk_macos/native_hevc_frames", binaryMessenger: registrar.messenger)
      nativeFrames.setStreamHandler(nativeHevc)
      NativeHevcCaptureProbe.startIfRequested()
    }
  }

  /// Releases engine resources and stops hosting.
  func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    Task { @MainActor in
      (view?.window as? MainFlutterWindow)?.setHostActivity(false)
    }
    NotificationCenter.default.removeObserver(self)
    targetEvents = nil
    if #available(macOS 13.0, *) {
      (nativeHevcEvents as? NativeHevcCaptureChannel)?.detach()
    }
    nativeHevcEvents = nil
    stopHostingDisplay()
  }

  /// Subscribes to display target events.
  func onListen(
    withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    targetEvents = events
    return nil
  }

  /// Removes the display target listener.
  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    targetEvents = nil
    return nil
  }

  /// Reports changes that invalidate the selected capture target.
  @objc private func screenParametersChanged(_ notification: Notification) {
    let layoutLost = virtualHost.map { !$0.layout.matches($0.id) } ?? false
    if input.hasTarget && (!input.targetIsCurrent || layoutLost) {
      input.clearTarget()
      if #available(macOS 13.0, *) {
        (nativeHevcEvents as? NativeHevcCaptureChannel)?.stop()
      }
      targetEvents?("targetLost")
    }
  }

  /// Releases host resources before application exit.
  @MainActor @objc private func applicationWillTerminate(_ notification: Notification) {
    (view?.window as? MainFlutterWindow)?.setHostActivity(false)
    stopHostingDisplay()
  }

  /// Stops input and releases the active virtual display.
  private func stopHostingDisplay() {
    input.clearTarget()
    if #available(macOS 13.0, *) {
      (nativeHevcEvents as? NativeHevcCaptureChannel)?.stop()
    }
    virtualHost?.process.stop()
    virtualHost = nil
  }

  /// Waits for the previous display helper to exit before reconfiguration.
  @MainActor
  private func closeHostingDisplay() async {
    let previous = virtualHost
    stopHostingDisplay()
    await previous?.process.close()
  }

  /// Dispatches a desktop operation and completes its result.
  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let values = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "startBackgroundHosting", "attachBackgroundDisplay":
      guard #available(macOS 13.0, *) else {
        result(hostError("system", "Screen capture requires macOS 13 or later."))
        return
      }
      if let error = permissions(prompt: false) {
        result(error)
        return
      }
      let preparing = call.method == "startBackgroundHosting"
      Task { @MainActor in
        guard let window = view?.window as? MainFlutterWindow else {
          result(hostError("display", "Host window unavailable."))
          return
        }
        if !preparing { await wakeDisplayIfNeeded() }
        guard let capture = await backgroundDisplay(preparing: preparing) else {
          result(hostError("background_display", "macOS did not expose a primary display."))
          return
        }
        if preparing {
          window.setHostActivity(true)
          result(nil)
        } else {
          pin(capture, result: result)
        }
      }
    case "stopBackgroundHosting":
      Task { @MainActor in
        (view?.window as? MainFlutterWindow)?.setHostActivity(false)
        await closeHostingDisplay()
        result(nil)
      }
    case "wakeAddress":
      guard let name = values["interface"] as? String,
        let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface],
        let adapter = interfaces.first(where: { SCNetworkInterfaceGetBSDName($0) as String? == name })
      else {
        result(nil)
        return
      }
      result(SCNetworkInterfaceGetHardwareAddressString(adapter) as String?)
    case "nativeHevcClockUs":
      result(Int64(DispatchTime.now().uptimeNanoseconds / 1000))
    case "startNativeHevcCapture":
      guard #available(macOS 13.0, *),
        let nativeHevc = nativeHevcEvents as? NativeHevcCaptureChannel
      else {
        result(hostError("system", "HEVC capture requires macOS 13 or later."))
        return
      }
      nativeHevc.start(values, result: result)
    case "requestNativeHevcKeyframe":
      if #available(macOS 13.0, *) {
        (nativeHevcEvents as? NativeHevcCaptureChannel)?.requestKeyFrame()
      }
      result(nil)
    case "stopNativeHevcCapture":
      if #available(macOS 13.0, *),
        let nativeHevc = nativeHevcEvents as? NativeHevcCaptureChannel
      {
        nativeHevc.stop(result: result)
      } else {
        result(nil)
      }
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
        result(hostError("system", "Screen capture requires macOS 13 or later."))
        return
      }
      if preparing {
        result(nil)
        return
      }
      let refreshRate = values["refreshRate"] as? Int ?? 60
      let existing = values["existing"] as? Bool ?? false
      let mirror = values["mirror"] as? Bool ?? true
      guard let width = values["width"] as? Int, let height = values["height"] as? Int,
        let primary = values["primary"] as? Bool,
        [60, 90, 120].contains(refreshRate),
        let pixelWidth = UInt32(exactly: width), let pixelHeight = UInt32(exactly: height),
        PunkVirtualDisplaySupportsGeometry(pixelWidth, pixelHeight)
      else {
        result(hostError("display", "Invalid display settings."))
        return
      }
      let layout: VirtualDisplayLayout = primary ? (mirror ? .mirrored : .unmirrored) : .extended
      Task { @MainActor in
        // Only a verified session offer reaches pinInputTarget. Discovery and
        // enabling hosting must never wake the display.
        if !benchmarkExistingDisplay {
          await wakeDisplayIfNeeded()
        }
        let capture = if benchmarkExistingDisplay {
          existingDisplayForBenchmark(width: width, height: height, refreshRate: refreshRate)
        } else if existing {
          await configureCurrentDisplay()
        } else {
          await configureDisplay(width: width, height: height, layout: layout,
                                 refreshRate: refreshRate)
        }
        guard let capture
        else {
          if existing {
            result(hostError("display", "Primary display unavailable for capture."))
            return
          }
          result(hostError(
            "virtual_display", primary
              ? "macOS could not make the virtual display primary."
              : "macOS did not provide a separate virtual display."))
          return
        }
        pin(capture, result: result)
      }
    case "releaseHostingDisplay":
      Task { @MainActor in
        await closeHostingDisplay()
        result(nil)
      }
    case "clearInputTarget":
      input.clearTarget()
      result(nil)
    case "releaseAll":
      input.releaseAll()
      result(nil)
    case "move", "button", "scroll", "key":
      if benchmarkExistingDisplay {
        result(nil)
        return
      }
      guard input.targetIsCurrent && CGPreflightPostEventAccess() else {
        input.clearTarget()
        result(hostError("input", "The display changed or input permission was revoked."))
        return
      }
      result(applyInput(call.method, values: values))
    case "setFullscreen":
      guard let window = view?.window, let enabled = values["enabled"] as? Bool else {
        result(FlutterError(code: "macos_window", message: "Window unavailable.", details: nil))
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

  /// Seals or opens installation data off the main thread.
  private func transformTrustState(
    values: [String: Any], protecting: Bool, result: @escaping FlutterResult
  ) {
    guard let scope = values["scope"] as? String,
      let data = values["data"] as? FlutterStandardTypedData,
      data.type == .uInt8
    else {
      result(FlutterError(
        code: "macos_trust_state", message: "Invalid trust data.", details: nil))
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
          message: "Keychain did not provide a trust key.",
          details: Int(status))
      } catch {
        output = FlutterError(
          code: "macos_trust_state",
          message: "Could not protect or verify trust data.", details: nil)
      }
      DispatchQueue.main.async { result(output) }
    }
  }

  /// Requests the same display wake as local activity without injecting input.
  @MainActor
  private func wakeDisplayIfNeeded() async {
    let display = CGMainDisplayID()
    guard display != kCGNullDirectDisplay, CGDisplayIsAsleep(display) != 0 else { return }
    let status = IOPMAssertionDeclareUserActivity(
      "PSH remote desktop connection" as CFString, kIOPMUserActiveLocal, &displayActivity)
    guard status == kIOReturnSuccess else {
      NSLog("PSH display wake request failed: %d", status)
      return
    }

    // WindowServer can briefly expose the old display geometry after wake.
    // Bound the wait so a disconnected monitor never blocks virtual capture.
    for _ in 0..<20 {
      try? await Task.sleep(nanoseconds: 100_000_000)
      if Task.isCancelled { return }
      if CGDisplayIsAsleep(CGMainDisplayID()) == 0 {
        try? await Task.sleep(nanoseconds: 250_000_000)
        return
      }
    }
  }

  /// Selects a capture display and applies the requested layout.
  @available(macOS 13.0, *)
  @MainActor
  private func configureDisplay(
    width: Int, height: Int, layout: VirtualDisplayLayout, refreshRate: Int
  ) async -> (
    target: DisplayTarget, width: Int, height: Int
  )? {
    await closeHostingDisplay()

    let candidates: [(Int, Int)] = [4, 3, 2].flatMap { scale in
      let candidateWidth = (width * scale / 4) & ~1
      let candidateHeight = (height * scale / 4) & ~1
      // Some versions of WindowServer reject a 3840-wide mode at 1x scale.
      if candidateWidth == 3840 {
        return [(candidateWidth, candidateHeight), (3838, candidateHeight)]
      }
      return [(candidateWidth, candidateHeight)]
    }
    for (pixelWidth, pixelHeight) in candidates {
      guard PunkVirtualDisplaySupportsGeometry(UInt32(pixelWidth), UInt32(pixelHeight))
      else { break }
      do {
        let process = try VirtualDisplayProcess(
          width: pixelWidth, height: pixelHeight, layout: layout, refreshRate: refreshRate)
        guard let id = try await process.displayID() else {
          await process.close()
          continue
        }
        let configured = VirtualHost(
          process: process, id: id, width: pixelWidth, height: pixelHeight, layout: layout,
          refreshRate: refreshRate)
        for _ in 0..<12 {
          if let capture = await captureTarget(virtual: configured) {
            virtualHost = configured
            NSLog("PSH virtual display ready: id=%u %dx%d @ %d Hz layout=%@",
              id, pixelWidth, pixelHeight, refreshRate, layout.rawValue)
            return capture
          }
          try await Task.sleep(nanoseconds: 100_000_000)
        }
        await process.close()
      } catch {
        NSLog("PSH virtual display: %@", error.localizedDescription)
      }
    }
    return nil
  }

  /// Returns the capture target when its geometry and refresh rate match.
  @available(macOS 13.0, *)
  @MainActor
  private func captureTarget(virtual: VirtualHost) async -> (
    target: DisplayTarget, width: Int, height: Int
  )? {
    do {
      let content = try await SCShareableContent.current
      let id = virtual.id
      guard let screen = content.displays.first(where: { $0.displayID == id }),
        let target = DisplayTarget(id: id), virtual.layout.matches(id)
      else { return nil }
      let width = Int((Double(screen.width) * target.pixelScale).rounded())
      let height = Int((Double(screen.height) * target.pixelScale).rounded())
      // flutter_webrtc 1.7.0 derives ScreenCaptureKit resolution from CGDisplayMode.
      guard let mode = CGDisplayCopyDisplayMode(id), mode.width > 0,
        width == virtual.width, height == virtual.height,
        virtual.refreshRate == 60 || abs(mode.refreshRate - Double(virtual.refreshRate)) < 0.5
      else { return nil }
      return (target, width, height)
    } catch {
      NSLog("PSH display enumeration: %@", error.localizedDescription)
      return nil
    }
  }

  /// Only called after an authenticated offer. Preparing a desktop alone
  /// must not start capture or make input available.
  private func pin(
    _ capture: (target: DisplayTarget, width: Int, height: Int), result: FlutterResult
  ) {
    input.pin(capture.target)
    result([
      "sourceId": String(capture.target.id),
      "width": capture.width,
      "height": capture.height,
    ])
  }

  /// Prefer the console desktop so that macOS owns both the login prompt and
  /// its input. A headless host may need a virtual primary before it locks.
  @MainActor
  @available(macOS 13.0, *)
  private func backgroundDisplay(preparing: Bool) async -> (
    target: DisplayTarget, width: Int, height: Int
  )? {
    if let current = await currentDisplay() { return current }
    if !preparing {
      // On wake the window server may briefly be unavailable. Never displace
      // an existing system prompt with a new virtual screen during reconnect.
      for _ in 0..<10 {
        try? await Task.sleep(nanoseconds: 150_000_000)
        if Task.isCancelled { return nil }
        if let current = await currentDisplay() { return current }
      }
      // The physical monitor may have been unplugged since preparation.
      guard CGMainDisplayID() == kCGNullDirectDisplay else { return nil }
    }
    return await configureDisplay(width: 1920, height: 1080, layout: .unmirrored, refreshRate: 60)
  }

  /// Selects the current primary display for capture.
  @MainActor
  @available(macOS 13.0, *)
  private func configureCurrentDisplay() async -> (target: DisplayTarget, width: Int, height: Int)? {
    await closeHostingDisplay()
    return await currentDisplay()
  }

  @MainActor
  @available(macOS 13.0, *)
  private func currentDisplay() async -> (target: DisplayTarget, width: Int, height: Int)? {
    do {
      let content = try await SCShareableContent.current
      let id = CGMainDisplayID()
      guard let target = DisplayTarget(id: id), let mode = CGDisplayCopyDisplayMode(id),
        mode.pixelWidth > 0, mode.pixelHeight > 0,
        content.displays.contains(where: { $0.displayID == id })
      else { return nil }
      return (target, mode.pixelWidth, mode.pixelHeight)
    } catch {
      NSLog("PSH main display enumeration: %@", error.localizedDescription)
      return nil
    }
  }

  /// Finds an existing display matching the benchmark mode.
  @MainActor
  private func existingDisplayForBenchmark(width: Int, height: Int, refreshRate: Int) -> (
    target: DisplayTarget, width: Int, height: Int
  )? {
    let id = CGMainDisplayID()
    guard let mode = CGDisplayCopyDisplayMode(id),
          mode.pixelWidth == width, mode.pixelHeight == height,
          refreshRate == 60 || abs(mode.refreshRate - Double(refreshRate)) < 0.5,
          let target = DisplayTarget(id: id)
    else { return nil }
    return (target, width, height)
  }

  /// Checks host permissions and optionally requests access.
  private func permissions(prompt: Bool) -> FlutterError? {
    if !CGPreflightScreenCaptureAccess() && !(prompt && CGRequestScreenCaptureAccess()) {
      return hostError(
        "screen_permission",
        "Allow PSH under "
          + "Screen & System Audio Recording. Restart the app "
          + "and enable hosting again."
      )
    }
    if !benchmarkExistingDisplay, !CGPreflightPostEventAccess(), !(prompt && CGRequestPostEventAccess()) {
      return hostError(
        "accessibility_permission",
        "Allow PSH under Accessibility "
          + "and enable hosting again."
      )
    }
    return nil
  }

  /// Validates and dispatches a remote input command.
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
    return hostError("input", "Invalid input command.")
  }

  /// Accepts a finite coordinate in the normalized input range.
  private func coordinate(_ value: Any?) -> Double? {
    guard let number = value as? Double, (0...1).contains(number) else { return nil }
    return number
  }

  /// Builds a platform error for a host operation.
  private func hostError(_ code: String, _ message: String) -> FlutterError {
    FlutterError(code: "macos_host_\(code)", message: message, details: nil)
  }
}
