import 'dart:ffi' as ffi;

/// Small pure-Dart FFI bridge to user32.dll.
/// No Flutter native plugin or C++ runner modification is required.
/// Instantiate/use only on Windows.
class HydraWindowsNativeInput {
  HydraWindowsNativeInput._();

  static final ffi.DynamicLibrary _user32 = ffi.DynamicLibrary.open('user32.dll');

  static final void Function(int, int, int, int, int) _mouseEvent =
      _user32.lookupFunction<_MouseEventNative, _MouseEventDart>('mouse_event');
  static final int Function(int, int) _setCursorPos =
      _user32.lookupFunction<_SetCursorPosNative, _SetCursorPosDart>('SetCursorPos');

  static final void Function(int, int, int, int) _keybdEvent =
      _user32.lookupFunction<_KeybdEventNative, _KeybdEventDart>('keybd_event');

  static final int Function(int, int, int, int) _sendMessage =
      _user32.lookupFunction<_SendMessageNative, _SendMessageDart>('SendMessageW');

  static void moveMouse(int dx, int dy) {
    _mouseEvent(0x0001, dx & 0xFFFFFFFF, dy & 0xFFFFFFFF, 0, 0);
  }

  static void moveMouseAbsolute(int x, int y) {
    if (_setCursorPos(x, y) == 0) {
      throw StateError('SetCursorPos вернул FALSE.');
    }
  }

  static void clickMouse(String button) {
    final flags = switch (button) {
      'left' => (0x0002, 0x0004),
      'right' => (0x0008, 0x0010),
      'middle' => (0x0020, 0x0040),
      _ => throw ArgumentError.value(button, 'button'),
    };
    _mouseEvent(flags.$1, 0, 0, 0, 0);
    _mouseEvent(flags.$2, 0, 0, 0, 0);
  }

  static void scrollMouse(int delta) {
    final clamped = delta.clamp(-1200, 1200).toInt();
    _mouseEvent(0x0800, 0, 0, clamped & 0xFFFFFFFF, 0);
  }

  static void key(int virtualKey, bool down, {bool forceExtended = false}) {
    const extendedKeys = <int>{
      0x2C, // Print Screen
      0x2D, // Insert
      0x2E, // Delete
      0x21, // Page Up
      0x22, // Page Down
      0x23, // End
      0x24, // Home
      0x25, // Left
      0x26, // Up
      0x27, // Right
      0x28, // Down
      0x5B, // Left Windows
      0x5C, // Right Windows
      0x5D, // Application/Menu
      0x6F, // Numpad divide
    };
    final flags = (down ? 0 : 0x0002) | ((forceExtended || extendedKeys.contains(virtualKey)) ? 0x0001 : 0);
    _keybdEvent(virtualKey & 0xFF, 0, flags, 0);
  }

  static void keyCombo(List<int> virtualKeys) {
    for (final keyCode in virtualKeys) {
      key(keyCode, true);
    }
    for (final keyCode in virtualKeys.reversed) {
      key(keyCode, false);
    }
  }

  static void turnOffMonitor() {
    // HWND_BROADCAST, WM_SYSCOMMAND, SC_MONITORPOWER, POWER_OFF.
    _sendMessage(0xFFFF, 0x0112, 0xF170, 2);
  }
}

typedef _MouseEventNative = ffi.Void Function(
  ffi.Uint32,
  ffi.Uint32,
  ffi.Uint32,
  ffi.Uint32,
  ffi.IntPtr,
);
typedef _MouseEventDart = void Function(int, int, int, int, int);

typedef _KeybdEventNative = ffi.Void Function(
  ffi.Uint8,
  ffi.Uint8,
  ffi.Uint32,
  ffi.IntPtr,
);
typedef _KeybdEventDart = void Function(int, int, int, int);

typedef _SendMessageNative = ffi.IntPtr Function(
  ffi.IntPtr,
  ffi.Uint32,
  ffi.IntPtr,
  ffi.IntPtr,
);
typedef _SendMessageDart = int Function(int, int, int, int);

typedef _SetCursorPosNative = ffi.Int32 Function(ffi.Int32, ffi.Int32);
typedef _SetCursorPosDart = int Function(int, int);
