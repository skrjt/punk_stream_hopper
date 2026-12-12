import CoreGraphics
import Darwin
import Foundation
import PunkVirtualDisplay

enum VirtualDisplayLayout: String {
  case extended
  case mirrored = "primary"
  case unmirrored = "virtual-primary"

  func matches(_ display: CGDirectDisplayID) -> Bool {
    if self == .extended { return true }
    guard CGMainDisplayID() == display else { return false }
    return onlineDisplayIDs()?.allSatisfy {
      if $0 == display { return true }
      let mirrorsVirtualDisplay = CGDisplayMirrorsDisplay($0) == display
      return self == .mirrored ? mirrorsVirtualDisplay : !mirrorsVirtualDisplay
    } == true
  }
}

/// Creates the virtual display before AppKit initializes its display state.
public enum PunkVirtualDisplayHelper {
  fileprivate static let argument = "--punk-virtual-display"

  public static func runIfRequested() -> Bool {
    let arguments = CommandLine.arguments
    guard arguments.count > 1, arguments[1] == argument else { return false }
    guard arguments.count >= 4, let width = UInt32(arguments[2]),
      let height = UInt32(arguments[3])
    else { return true }
    var options = arguments.dropFirst(4)
    let layout = options.first.flatMap(VirtualDisplayLayout.init(rawValue:))
    if layout != nil { options = options.dropFirst() }
    let refreshRate = options.first.map { UInt32($0) ?? 0 } ?? 60
    guard options.count <= 1, [60, 90, 120].contains(refreshRate) else { return true }

    autoreleasepool {
      do {
        let display = try PunkVirtualDisplay(
          pixelWidth: width, pixelHeight: height, refreshRate: refreshRate)
        if let layout, layout != .extended, !useAsPrimary(display.displayID, layout: layout) {
          NSLog("Punk virtual display: WindowServer rejected the primary display layout")
          return
        }
        FileHandle.standardOutput.write(Data("\(display.displayID)\n".utf8))
        // The pipe closes automatically if the app exits or crashes.
        withExtendedLifetime(display) {
          _ = FileHandle.standardInput.readData(ofLength: 1)
        }
      } catch {
        NSLog("Punk virtual display: %@", error.localizedDescription)
      }
    }
    return true
  }

  private static func useAsPrimary(_ display: CGDirectDisplayID, layout: VirtualDisplayLayout) -> Bool {
    guard let online = onlineDisplayIDs(), online.contains(display) else { return false }
    let physical = online.filter { $0 != display }
    if physical.isEmpty { return CGMainDisplayID() == display }

    var configuration: CGDisplayConfigRef?
    guard CGBeginDisplayConfiguration(&configuration) == .success, let configuration
    else { return false }
    var committed = false
    defer { if !committed { CGCancelDisplayConfiguration(configuration) } }
    if layout == .mirrored {
      for follower in physical {
        guard CGConfigureDisplayMirrorOfDisplay(configuration, follower, display) == .success
        else { return false }
      }
    } else {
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
    }
    // The configuration belongs to this helper. WindowServer restores the login layout
    // when it exits, including when the app crashes and closes the lifetime pipe.
    committed = true
    return CGCompleteDisplayConfiguration(configuration, .forAppOnly) == .success
      && layout.matches(display)
  }
}

private func onlineDisplayIDs() -> [CGDirectDisplayID]? {
  var count: UInt32 = 0
  guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return nil }
  var displays = [CGDirectDisplayID](repeating: kCGNullDirectDisplay, count: Int(count))
  guard CGGetOnlineDisplayList(count, &displays, &count) == .success else { return nil }
  return Array(displays.prefix(Int(count)))
}

final class VirtualDisplayProcess {
  private let process = Process()
  private let output = Pipe()
  private var lifetime: FileHandle?

  init(width: Int, height: Int, layout: VirtualDisplayLayout, refreshRate: Int) throws {
    let input = Pipe()
    process.executableURL = Bundle.main.executableURL
    var arguments = [PunkVirtualDisplayHelper.argument, String(width), String(height)]
    if layout != .extended { arguments.append(layout.rawValue) }
    if refreshRate != 60 { arguments.append(String(refreshRate)) }
    process.arguments = arguments
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.standardError
    lifetime = input.fileHandleForWriting
    try process.run()
  }

  deinit { stop() }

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

  func stop() {
    try? lifetime?.close()
    lifetime = nil
  }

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
}
