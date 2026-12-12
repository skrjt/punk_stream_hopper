import AppKit
import CoreGraphics

struct DisplayTarget: Equatable {
  let id: CGDirectDisplayID
  let bounds: CGRect
  let rotation: Double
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

  func point(x: Double, y: Double) -> CGPoint {
    CGPoint(x: bounds.minX + x * (bounds.width - 1), y: bounds.minY + y * (bounds.height - 1))
  }
}

enum MouseButton: Int {
  case left = 1
  case right = 2
  case middle = 4
  case back = 8
  case forward = 16

  var number: CGMouseButton {
    switch self {
    case .left: return .left
    case .right: return .right
    case .middle: return .center
    case .back: return CGMouseButton(rawValue: 3)!
    case .forward: return CGMouseButton(rawValue: 4)!
    }
  }

  var down: CGEventType {
    switch self {
    case .left: return .leftMouseDown
    case .right: return .rightMouseDown
    default: return .otherMouseDown
    }
  }

  var up: CGEventType {
    switch self {
    case .left: return .leftMouseUp
    case .right: return .rightMouseUp
    default: return .otherMouseUp
    }
  }

  var dragged: CGEventType {
    switch self {
    case .left: return .leftMouseDragged
    case .right: return .rightMouseDragged
    default: return .otherMouseDragged
    }
  }
}

final class DesktopInput {
  private struct PressedButton {
    let button: MouseButton
    let eventNumber: Int64
    let clickCount: Int64
  }

  private struct Click {
    let button: MouseButton
    let point: CGPoint
    let time: TimeInterval
    let count: Int64
  }

  private let source = CGEventSource(stateID: .privateState)
  private var target: DisplayTarget?
  private var keys: [CGKeyCode] = []
  private var buttons: [PressedButton] = []
  private var pointer = CGPoint.zero
  private var lastClick: Click?
  private var eventNumber: Int64 = 0

  var hasTarget: Bool { target != nil }

  var targetIsCurrent: Bool {
    guard let target else { return false }
    return DisplayTarget(id: target.id) == target
  }

  func pin(_ target: DisplayTarget) {
    clearTarget()
    self.target = target
    pointer = CGEvent(source: nil)?.location ?? target.bounds.origin
  }

  func clearTarget() {
    releaseAll()
    target = nil
  }

  func move(x: Double, y: Double) {
    guard let target else { return }
    pointer = target.point(x: x, y: y)
    let held = buttons.last
    postMouse(held?.button.dragged ?? .mouseMoved, held: held)
  }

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

  func scroll(dx: Double, dy: Double) {
    let vertical = Int32(-dy.rounded())
    let horizontal = Int32(-dx.rounded())
    guard vertical != 0 || horizontal != 0 else { return }
    post(CGEvent(
      scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
      wheel1: vertical, wheel2: horizontal, wheel3: 0))
  }

  func key(usage: Int, pressed: Bool) {
    guard let code = macKeyCode(for: usage) else { return }
    let index = keys.firstIndex(of: code)
    if pressed {
      if index == nil {
        keys.append(code)
      } else if modifierFlag(for: code) != nil {
        return
      }
      postKey(code, down: true, repeatKey: index != nil)
    } else if let index {
      keys.remove(at: index)
      postKey(code, down: false)
    }
  }

  func releaseAll() {
    while let held = buttons.popLast() {
      postMouse(held.button.up, held: held)
    }
    while let code = keys.popLast() {
      postKey(code, down: false)
    }
    lastClick = nil
  }

  private func postKey(_ code: CGKeyCode, down: Bool, repeatKey: Bool = false) {
    let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
    if repeatKey { event?.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
    post(event)
  }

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

  private func post(_ event: CGEvent?) {
    guard let event else { return }
    let managedModifiers: CGEventFlags = [
      .maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn,
    ]
    event.flags = keys.reduce(into: event.flags.subtracting(managedModifiers)) { flags, code in
      if let modifier = modifierFlag(for: code) { flags.formUnion(modifier) }
    }
    event.post(tap: .cghidEventTap)
  }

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
