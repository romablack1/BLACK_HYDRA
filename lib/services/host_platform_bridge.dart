import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class HydraScreenFrame {
  const HydraScreenFrame({required this.mimeType, required this.bytes});

  final String mimeType;
  final Uint8List bytes;
}

class HydraCaptureStatus {
  const HydraCaptureStatus({required this.active, this.message});

  final bool active;
  final String? message;
}

class HydraPickedFile {
  const HydraPickedFile({required this.name, required this.path, required this.size});
  final String name;
  final String path;
  final int size;
}

/// Android-only bridge for explicitly consented screen capture and
/// AccessibilityService controls. Other platforms return safe unsupported
/// results and continue using the desktop screenshot providers.
class HostPlatformBridge {
  HostPlatformBridge._();

  static const MethodChannel _methods = MethodChannel('black_hydra/host');
  static const EventChannel _frames = EventChannel('black_hydra/screen_frames');
  static const EventChannel _captureStatus = EventChannel('black_hydra/screen_capture_status');

  static bool get isSupported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  static bool get isIOS => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
  static bool get supportsKeepScreenOn => isSupported || isIOS;
  static bool get supportsStreamingFilePicker => isSupported || isIOS;

  /// Best-effort iOS jailbreak compatibility check; not a security boundary.
  static Future<Map<String, Object?>> checkIOSJailbreak() async {
    if (!isIOS) return const <String, Object?>{'jailbroken': false, 'signals': <String>[]};
    try {
      final result = await _methods.invokeMapMethod<String, Object?>('checkJailbreak');
      return result ?? const <String, Object?>{'jailbroken': false, 'signals': <String>[]};
    } on PlatformException {
      return const <String, Object?>{'jailbroken': false, 'signals': <String>[], 'error': 'Native jailbreak check failed'};
    } on MissingPluginException {
      return const <String, Object?>{'jailbroken': false, 'signals': <String>[], 'error': 'iOS host channel is unavailable'};
    }
  }

  static Stream<HydraScreenFrame> get screenFrames => _frames
      .receiveBroadcastStream()
      .where((event) => event is Map)
      .map((event) {
        final map = Map<Object?, Object?>.from(event as Map);
        final data = map['bytes'];
        final mime = map['mime']?.toString() ?? 'image/jpeg';
        if (data is Uint8List) {
          return HydraScreenFrame(mimeType: mime, bytes: data);
        }
        if (data is List<int>) {
          return HydraScreenFrame(mimeType: mime, bytes: Uint8List.fromList(data));
        }
        throw const FormatException('Android returned an invalid screen frame.');
      });

  static Stream<HydraCaptureStatus> get captureStatuses => _captureStatus
      .receiveBroadcastStream()
      .where((event) => event is Map)
      .map((event) {
        final map = Map<Object?, Object?>.from(event as Map);
        return HydraCaptureStatus(
          active: map['active'] == true,
          message: map['message']?.toString(),
        );
      });


  static Future<Map<String, Object?>> getAndroidTelemetry() async {
    if (!isSupported) return const <String, Object?>{};
    try {
      final result = await _methods.invokeMapMethod<String, Object?>('getDeviceTelemetry');
      return result ?? const <String, Object?>{};
    } on PlatformException {
      return const <String, Object?>{};
    } on MissingPluginException {
      return const <String, Object?>{};
    }
  }

  static Future<void> setKeepScreenOn(bool enabled) async {
    if (!supportsKeepScreenOn) return;
    try {
      await _methods.invokeMethod<void>('setKeepScreenOn', <String, Object?>{'enabled': enabled});
    } on PlatformException {
      // A detached Activity should not break a remote session shutdown.
    } on MissingPluginException {
      // Older installations can still use the host without this optional flag.
    }
  }

  static Future<bool> isAccessibilityEnabled() async {
    if (!isSupported) return false;
    try {
      return await _methods.invokeMethod<bool>('isAccessibilityEnabled') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<void> openAccessibilitySettings() async {
    if (!isSupported) throw UnsupportedError('Accessibility доступен только на Android.');
    await _methods.invokeMethod<void>('openAccessibilitySettings');
  }

  /// Starts a new MediaProjection session. Android displays its system consent
  /// dialog every time, as required by Android 14+.
  static Future<bool> requestScreenCapture() async {
    if (!isSupported) return false;
    return await _methods.invokeMethod<bool>('requestScreenCapture') ?? false;
  }

  static Future<void> stopScreenCapture() async {
    if (!isSupported) return;
    await _methods.invokeMethod<void>('stopScreenCapture');
  }

  static Future<bool> dispatchGesture({
    required String action,
    required double x,
    required double y,
    double? endX,
    double? endY,
    int durationMs = 250,
  }) async {
    if (!isSupported) return false;
    return await _methods.invokeMethod<bool>('dispatchGesture', {
          'action': action,
          'x': x,
          'y': y,
          'endX': endX,
          'endY': endY,
          'durationMs': durationMs,
        }) ??
        false;
  }

  static Future<bool> performGlobalAction(String action) async {
    if (!isSupported) return false;
    return await _methods.invokeMethod<bool>('performGlobalAction', {'action': action}) ?? false;
  }

  static Future<bool> setFocusedText(String text) async {
    if (!isSupported) return false;
    return await _methods.invokeMethod<bool>('setFocusedText', {'text': text}) ?? false;
  }

  /// Opens the native document picker and streams the selected document into
  /// an app-private temporary file. The returned path is read incrementally by
  /// File.openRead; file bytes are never marshalled through a MethodChannel.
  static Future<HydraPickedFile?> pickUploadFile() async {
    if (!supportsStreamingFilePicker) return null;
    final result = await _methods.invokeMapMethod<String, Object?>('pickUploadFile');
    if (result == null) return null;
    final name = result['name']?.toString() ?? 'upload.bin';
    final path = result['path']?.toString() ?? '';
    final size = (result['size'] as num?)?.toInt() ?? -1;
    if (path.isEmpty || size < 0) throw const FormatException('Native file picker returned no staged file path.');
    return HydraPickedFile(name: name, path: path, size: size);
  }

  static Future<void> clearPickedFileTemp() async {
    if (!supportsStreamingFilePicker) return;
    try {
      await _methods.invokeMethod<void>('clearPickedFileTemp');
    } on PlatformException {
      // Upload already succeeded; stale app-private temp data can be removed later.
    } on MissingPluginException {
      // Keep old installations usable.
    }
  }

  static Future<String> downloadsDirectory() async {
    if (!supportsStreamingFilePicker) throw UnsupportedError('Native downloads directory is available on Android and iOS.');
    final path = await _methods.invokeMethod<String>('downloadsDirectory');
    if (path == null || path.isEmpty) throw StateError('Android downloads directory is unavailable.');
    return path;
  }
}
