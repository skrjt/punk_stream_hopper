import AppKit
import CoreGraphics

/// Snapshot of an active display with nonempty bounds.
struct DisplayTarget: Equatable {
  /// System display identifier.
  let id: CGDirectDisplayID

  /// Visible rectangle in global screen coordinates.
  let bounds: CGRect

  /// Clockwise rotation in degrees.
  let rotation: Double

  /// Physical pixels per logical point.
  let pixelScale: Double

  init?(id: CGDirectDisplayID) {
    guard id != kCGNullDirectDisplay, CGDisplayIsActive(id) != 0 else { return nil }
    let bounds = CGDisplayBounds(id)
    guard bounds.width >= 1, bounds.height >= 1 else { return nil }
    self.id = id
    self.bounds = bounds
    rotation = CGDisplayRotation(id)
    if let mode = CGDisplayCopyDisplayMode(id), mode.width > 0 {
      pixelScale = Double(mode.pixelWidth) / Double(mode.width)
    } else {
      let screen = NSScreen.screens.first {
        ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
          .uint32Value == id
      }
      pixelScale = Double(screen?.backingScaleFactor ?? 1)
    }
  }

  /// Maps normalized coordinates to a point within the display.
  func point(x: Double, y: Double) -> CGPoint {
    CGPoint(x: bounds.minX + x * (bounds.width - 1), y: bounds.minY + y * (bounds.height - 1))
  }
}

/// Supported pointer buttons and their input masks.
enum MouseButton: Int {
  /// Primary click.
  case left = 1

  /// Secondary click.
  case right = 2

  /// Wheel click.
  case middle = 4

  /// Backward navigation.
  case back = 8

  /// Forward navigation.
  case forward = 16

  /// Button identifier for pointer events.
  var number: CGMouseButton {
    switch self {
    case .left: return .left
    case .right: return .right
    case .middle: return .center
    case .back: return CGMouseButton(rawValue: 3)!
    case .forward: return CGMouseButton(rawValue: 4)!
    }
  }

  /// Event type for pressing this button.
  var down: CGEventType {
    switch self {
    case .left: return .leftMouseDown
    case .right: return .rightMouseDown
    default: return .otherMouseDown
    }
  }

  /// Event type for releasing this button.
  var up: CGEventType {
    switch self {
    case .left: return .leftMouseUp
    case .right: return .rightMouseUp
    default: return .otherMouseUp
    }
  }

  /// Motion event type while the button is held.
  var dragged: CGEventType {
    switch self {
    case .left: return .leftMouseDragged
    case .right: return .rightMouseDragged
    default: return .otherMouseDragged
    }
  }
}

/// Tracks and delivers remote input for a pinned display.
final class DesktopInput {
  /// Pointer state retained until release.
  private struct PressedButton {
    /// Button currently held.
    let button: MouseButton

    /// Identifier shared by the press and release.
    let eventNumber: Int64

    /// Position of this press in a multi-click sequence.
    let clickCount: Int64
  }

  /// Previous press used to recognize repeated clicks.
  private struct Click {
    /// Button of the previous press.
    let button: MouseButton

    /// Previous click location in global coordinates.
    let point: CGPoint

    /// Time of the previous press in seconds.
    let time: TimeInterval

    /// Length of the current click sequence.
    let count: Int64
  }

  /// Event source with independent input state.
  private let source = CGEventSource(stateID: .privateState)

  /// Display currently accepting remote input.
  private var target: DisplayTarget?

  /// Held keys in press order.
  private var keys: [CGKeyCode] = []

  /// Held buttons in press order.
  private var buttons: [PressedButton] = []

  /// Latest pointer position in global coordinates.
  private var pointer = CGPoint.zero

  /// Previous click eligible for combination.
  private var lastClick: Click?

  /// Counter used to associate button transitions.
  private var eventNumber: Int64 = 0

  /// Whether a display is pinned.
  var hasTarget: Bool { target != nil }

  /// Whether the pinned display still has the expected geometry.
  var targetIsCurrent: Bool {
    guard let target else { return false }
    return DisplayTarget(id: target.id) == target
  }

  /// Selects the display for subsequent input.
  func pin(_ target: DisplayTarget) {
    clearTarget()
    self.target = target
    pointer = CGEvent(source: nil)?.location ?? target.bounds.origin
  }

  /// Releases held input and removes the display binding.
  func clearTarget() {
    releaseAll()
    target = nil
  }

  /// Moves or drags the pointer to normalized coordinates.
  func move(x: Double, y: Double) {
    guard let target else { return }
    pointer = target.point(x: x, y: y)
    let held = buttons.last
    postMouse(held?.button.dragged ?? .mouseMoved, held: held)
  }

  /// Presses or releases a button at the given normalized position.
  func button(_ button: MouseButton, pressed: Bool, x: Double, y: Double) {
    guard let target else { return }
    pointer = target.point(x: x, y: y)
    if pressed {
      guard !buttons.contains(where: { $0.button == button }) else { return }
      eventNumber &+= 1
      let held = PressedButton(
        button: button, eventNumber: eventNumber, clickCount: registerClick(button))
      buttons.append(held)
      postMouse(button.down, held: held)
    } else if let index = buttons.firstIndex(where: { $0.button == button }) {
      postMouse(button.up, held: buttons.remove(at: index))
    }
  }

  /// Sends horizontal and vertical scroll deltas.
  func scroll(dx: Double, dy: Double) {
    let vertical = Int32(-dy.rounded())
    let horizontal = Int32(-dx.rounded())
    guard vertical != 0 || horizontal != 0 else { return }
    post(CGEvent(
      scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
      wheel1: vertical, wheel2: horizontal, wheel3: 0))
  }

  /// Applies a keyboard transition for a macOS virtual key.
  func key(code: CGKeyCode, pressed: Bool) {
    let index = keys.firstIndex(of: code)
    if pressed {
      if index == nil {
        keys.append(code)
      } else if KeyMapping.modifierFlag(for: code) != nil {
        return
      }
      postKey(code, down: true, repeatKey: index != nil)
    } else if let index {
      keys.remove(at: index)
      postKey(code, down: false)
    }
  }

  /// Releases all held keys and pointer buttons.
  func releaseAll() {
    while let held = buttons.popLast() {
      postMouse(held.button.up, held: held)
    }
    while let code = keys.popLast() {
      postKey(code, down: false)
    }
    lastClick = nil
  }

  /// Posts a physical key transition with optional repeat status.
  private func postKey(_ code: CGKeyCode, down: Bool, repeatKey: Bool = false) {
    let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
    if KeyMapping.modifierFlag(for: code) != nil { event?.type = .flagsChanged }
    if repeatKey { event?.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
    post(event)
  }

  /// Posts a pointer event with the active click state.
  private func postMouse(_ type: CGEventType, held: PressedButton?) {
    let event = CGEvent(
      mouseEventSource: source, mouseType: type, mouseCursorPosition: pointer,
      mouseButton: held?.button.number ?? .left)
    if let held {
      event?.setIntegerValueField(.mouseEventNumber, value: held.eventNumber)
      event?.setIntegerValueField(.mouseEventClickState, value: held.clickCount)
    }
    post(event)
  }

  /// Applies held modifiers before posting an event.
  private func post(_ event: CGEvent?) {
    guard let event else { return }
    let managedModifiers: CGEventFlags = [
      .maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn,
    ]
    event.flags = keys.reduce(into: event.flags.subtracting(managedModifiers)) { flags, code in
      if let modifier = KeyMapping.modifierFlag(for: code) { flags.formUnion(modifier) }
    }
    event.post(tap: .cghidEventTap)
  }

  /// Updates the click sequence and returns its new count.
  private func registerClick(_ button: MouseButton) -> Int64 {
    let time = ProcessInfo.processInfo.systemUptime
    var count: Int64 = 1
    if let lastClick, lastClick.button == button,
      time - lastClick.time <= NSEvent.doubleClickInterval,
      abs(lastClick.point.x - pointer.x) <= 4, abs(lastClick.point.y - pointer.y) <= 4
    {
      count = lastClick.count + 1
    }
    lastClick = Click(button: button, point: pointer, time: time, count: count)
    return count
  }
}
