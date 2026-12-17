import Carbon
import CoreGraphics

/// Maps physical keyboard input to macOS events.
enum KeyMapping {
  /// Returns the modifier mask associated with a physical key.
  static func modifierFlag(for key: CGKeyCode) -> CGEventFlags? {
    switch Int(key) {
    case kVK_Control, kVK_RightControl: return .maskControl
    case kVK_Shift, kVK_RightShift: return .maskShift
    case kVK_Option, kVK_RightOption: return .maskAlternate
    case kVK_Command, kVK_RightCommand: return .maskCommand
    default: return nil
    }
  }
}
