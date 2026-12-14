import Carbon
import CoreGraphics

/// Maps physical keyboard input to macOS events.
enum KeyMapping {
  /// Letter key codes in HID usage order.
  private static let letterKeys = [
    kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G,
    kVK_ANSI_H, kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N,
    kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U,
    kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X, kVK_ANSI_Y, kVK_ANSI_Z,
  ]

  /// Number row codes in HID usage order.
  private static let numberKeys = [
    kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
    kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9, kVK_ANSI_0,
  ]

  /// Additional supported physical keys indexed by HID usage.
  private static let otherKeys: [Int: Int] = [
    0x28: kVK_Return, 0x29: kVK_Escape, 0x2a: kVK_Delete, 0x2b: kVK_Tab,
    0x2c: kVK_Space, 0x2d: kVK_ANSI_Minus, 0x2e: kVK_ANSI_Equal,
    0x2f: kVK_ANSI_LeftBracket, 0x30: kVK_ANSI_RightBracket,
    0x31: kVK_ANSI_Backslash, 0x32: kVK_ANSI_Backslash, 0x33: kVK_ANSI_Semicolon,
    0x34: kVK_ANSI_Quote, 0x35: kVK_ANSI_Grave, 0x36: kVK_ANSI_Comma,
    0x37: kVK_ANSI_Period, 0x38: kVK_ANSI_Slash, 0x39: kVK_CapsLock,
    0x3a: kVK_F1, 0x3b: kVK_F2, 0x3c: kVK_F3, 0x3d: kVK_F4,
    0x3e: kVK_F5, 0x3f: kVK_F6, 0x40: kVK_F7, 0x41: kVK_F8,
    0x42: kVK_F9, 0x43: kVK_F10, 0x44: kVK_F11, 0x45: kVK_F12,
    0x46: kVK_F13, 0x47: kVK_F14, 0x48: kVK_F15, 0x49: kVK_Help,
    0x4a: kVK_Home, 0x4b: kVK_PageUp, 0x4c: kVK_ForwardDelete, 0x4d: kVK_End,
    0x4e: kVK_PageDown, 0x4f: kVK_RightArrow, 0x50: kVK_LeftArrow,
    0x51: kVK_DownArrow, 0x52: kVK_UpArrow, 0x53: kVK_ANSI_KeypadClear,
    0x54: kVK_ANSI_KeypadDivide, 0x55: kVK_ANSI_KeypadMultiply,
    0x56: kVK_ANSI_KeypadMinus, 0x57: kVK_ANSI_KeypadPlus, 0x58: kVK_ANSI_KeypadEnter,
    0x59: kVK_ANSI_Keypad1, 0x5a: kVK_ANSI_Keypad2, 0x5b: kVK_ANSI_Keypad3,
    0x5c: kVK_ANSI_Keypad4, 0x5d: kVK_ANSI_Keypad5, 0x5e: kVK_ANSI_Keypad6,
    0x5f: kVK_ANSI_Keypad7, 0x60: kVK_ANSI_Keypad8, 0x61: kVK_ANSI_Keypad9,
    0x62: kVK_ANSI_Keypad0, 0x63: kVK_ANSI_KeypadDecimal, 0x64: kVK_ISO_Section,
    0x67: kVK_ANSI_KeypadEquals,
    0x68: kVK_F13, 0x69: kVK_F14, 0x6a: kVK_F15, 0x6b: kVK_F16,
    0x6c: kVK_F17, 0x6d: kVK_F18, 0x6e: kVK_F19, 0x6f: kVK_F20,
    0x87: kVK_JIS_Underscore, 0x89: kVK_JIS_Yen, 0x8c: kVK_JIS_KeypadComma,
    0x90: kVK_JIS_Kana, 0x91: kVK_JIS_Eisu,
    0xe0: kVK_Control, 0xe1: kVK_Shift, 0xe2: kVK_Option, 0xe3: kVK_Command,
    0xe4: kVK_RightControl, 0xe5: kVK_RightShift, 0xe6: kVK_RightOption, 0xe7: kVK_RightCommand,
  ]

  /// Returns the platform code for a supported USB keyboard usage.
  static func macKeyCode(for usage: Int) -> CGKeyCode? {
    guard (0x00070004...0x000700ff).contains(usage) else { return nil }
    let key = usage & 0xff
    switch key {
    case 0x04...0x1d: return CGKeyCode(letterKeys[key - 0x04])
    case 0x1e...0x27: return CGKeyCode(numberKeys[key - 0x1e])
    default: return otherKeys[key].map { CGKeyCode($0) }
    }
  }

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
