import CoreGraphics
import Darwin
import Foundation

/// Creates the virtual display before AppKit initializes its display state.
enum PunkVirtualDisplayHelper {
  /// Launch argument that selects helper mode.
  fileprivate static let argument = "--punk-virtual-display"

  /// Reject capture if another display mirrors the virtual desktop.
  static func isIndependentPrimary(_ display: CGDirectDisplayID) -> Bool {
    guard CGMainDisplayID() == display, CGDisplayMirrorsDisplay(display) == kCGNullDirectDisplay,
      let online = onlineDisplayIDs(), online.contains(display)
    else { return false }
    return online.allSatisfy { $0 == display || CGDisplayMirrorsDisplay($0) != display }
  }

  /// Enumerates the displays participating in the current layout.
  private static func onlineDisplayIDs() -> [CGDirectDisplayID]? {
    var count: UInt32 = 0
    guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return nil }
    var displays = [CGDirectDisplayID](repeating: kCGNullDirectDisplay, count: Int(count))
    guard CGGetOnlineDisplayList(count, &displays, &count) == .success else { return nil }
    return Array(displays.prefix(Int(count)))
  }

  /// Runs the helper and returns whether it handled the launch.
  static func runIfRequested() -> Bool {
    let arguments = CommandLine.arguments
    guard arguments.count > 1, arguments[1] == argument else { return false }
    guard arguments.count == 5, let width = UInt32(arguments[2]),
      let height = UInt32(arguments[3]), let refreshRate = UInt32(arguments[4]),
      [60, 90, 120].contains(refreshRate)
    else { return true }

    autoreleasepool {
      do {
        let display = try PunkVirtualDisplay(
          pixelWidth: width, pixelHeight: height, refreshRate: refreshRate)
        if !useAsPrimary(display.displayID) {
          NSLog("PSH virtual display: WindowServer rejected the primary display layout")
          return
        }
        FileHandle.standardOutput.write(Data("\(display.displayID)\n".utf8))
        // The pipe closes automatically if the app exits or crashes.
        withExtendedLifetime(display) {
          _ = FileHandle.standardInput.readData(ofLength: 1)
        }
      } catch {
        NSLog("PSH virtual display: %@", error.localizedDescription)
      }
    }
    return true
  }

  /// Places other desktops to the right of the virtual primary.
  private static func useAsPrimary(_ display: CGDirectDisplayID) -> Bool {
    guard let online = onlineDisplayIDs(), online.contains(display) else { return false }
    let physical = online.filter { $0 != display }
    if physical.isEmpty { return isIndependentPrimary(display) }

    var configuration: CGDisplayConfigRef?
    guard CGBeginDisplayConfiguration(&configuration) == .success, let configuration
    else { return false }
    var committed = false
    defer { if !committed { CGCancelDisplayConfiguration(configuration) } }
    var right = Int(CGDisplayBounds(display).width)
    for other in physical where CGDisplayIsActive(other) != 0
      && CGDisplayMirrorsDisplay(other) == kCGNullDirectDisplay
    {
      guard CGConfigureDisplayOrigin(configuration, other, Int32(right), 0) == .success
      else { return false }
      right += Int(CGDisplayBounds(other).width)
    }
    guard CGConfigureDisplayOrigin(configuration, display, 0, 0) == .success
    else { return false }
    // The configuration belongs to this helper. WindowServer restores the login layout
    // when it exits, including when the app crashes and closes the lifetime pipe.
    committed = true
    return CGCompleteDisplayConfiguration(configuration, .forAppOnly) == .success
      && isIndependentPrimary(display)
  }
}

/// Owns a helper process for the lifetime of a virtual display.
final class VirtualDisplayProcess {
  /// Child responsible for the display lease.
  private let process = Process()

  /// Pipe carrying the assigned display identifier.
  private let output = Pipe()

  /// Open handle that keeps the virtual display alive.
  private var lifetime: FileHandle?

  init(width: Int, height: Int, refreshRate: Int) throws {
    let input = Pipe()
    process.executableURL = Bundle.main.executableURL
    process.arguments = [PunkVirtualDisplayHelper.argument, String(width), String(height), String(refreshRate)]
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.standardError
    lifetime = input.fileHandleForWriting
    try process.run()
  }

  /// Waits for the helper to report its display identifier.
  func displayID() async throws -> CGDirectDisplayID? {
    let reader = output.fileHandleForReading
    let fd = reader.fileDescriptor
    guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { return nil }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64)
    for _ in 0..<30 {
      let count = buffer.withUnsafeMutableBytes { bytes in
        Darwin.read(fd, bytes.baseAddress, bytes.count)
      }
      if count > 0 {
        data.append(contentsOf: buffer.prefix(count))
        if let end = data.firstIndex(of: 10) {
          let value = UInt32(String(decoding: data[..<end], as: UTF8.self))
          return value == kCGNullDirectDisplay ? nil : value
        }
      } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
        return nil
      }
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    return nil
  }

  /// Signals the helper to release the display.
  func stop() {
    try? lifetime?.close()
    lifetime = nil
  }

  /// Requests shutdown and bounds the wait for process termination.
  func close() async {
    stop()
    // App shutdown can continue even if WindowServer stalls during removal.
    for _ in 0..<20 {
      if !process.isRunning { return }
      try? await Task.sleep(nanoseconds: 50_000_000)
    }
    if process.isRunning { process.terminate() }
    for _ in 0..<20 {
      if !process.isRunning { return }
      try? await Task.sleep(nanoseconds: 50_000_000)
    }
  }

  deinit { stop() }
}
