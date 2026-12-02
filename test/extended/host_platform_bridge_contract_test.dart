import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:black_hydra/services/host_platform_bridge.dart';

const _channel = MethodChannel('black_hydra/host');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  void mockHandler(Future<Object?> Function(MethodCall call) handler) {
    messenger.setMockMethodCallHandler(_channel, handler);
  }

  group('platform gates', () {
    test('Android exposes host bridge and native picker capabilities', () {
      expect(HostPlatformBridge.isSupported, isTrue);
      expect(HostPlatformBridge.isIOS, isFalse);
      expect(HostPlatformBridge.supportsKeepScreenOn, isTrue);
      expect(HostPlatformBridge.supportsStreamingFilePicker, isTrue);
    });

    test('iOS exposes only the shared keep-screen-on and file-picker APIs', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;

      expect(HostPlatformBridge.isSupported, isFalse);
      expect(HostPlatformBridge.isIOS, isTrue);
      expect(HostPlatformBridge.supportsKeepScreenOn, isTrue);
      expect(HostPlatformBridge.supportsStreamingFilePicker, isTrue);
    });

    test('Linux disables Android and iOS-only bridge operations', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;

      expect(HostPlatformBridge.isSupported, isFalse);
      expect(HostPlatformBridge.isIOS, isFalse);
      expect(HostPlatformBridge.supportsKeepScreenOn, isFalse);
      expect(HostPlatformBridge.supportsStreamingFilePicker, isFalse);
    });
  });

  group('iOS compatibility check', () {
    test('non-iOS platform returns a safe negative result without channel call', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      var called = false;
      mockHandler((call) async {
        called = true;
        return <String, Object?>{};
      });

      expect(
        await HostPlatformBridge.checkIOSJailbreak(),
        <String, Object?>{'jailbroken': false, 'signals': <String>[]},
      );
      expect(called, isFalse);
    });

    test('iOS returns native jailbreak status and signals', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      mockHandler((call) async {
        expect(call.method, 'checkJailbreak');
        return <String, Object?>{
          'jailbroken': true,
          'signals': <String>['/var/jb'],
        };
      });

      final result = await HostPlatformBridge.checkIOSJailbreak();
      expect(result['jailbroken'], isTrue);
      expect(result['signals'], <String>['/var/jb']);
    });

    test('iOS converts platform and missing-plugin errors into safe results', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      mockHandler((_) async => throw PlatformException(code: 'native_error'));

      final platformError = await HostPlatformBridge.checkIOSJailbreak();
      expect(platformError['jailbroken'], isFalse);
      expect(platformError['error'], 'Native jailbreak check failed');

      mockHandler((_) async => throw MissingPluginException());
      final missingPlugin = await HostPlatformBridge.checkIOSJailbreak();
      expect(missingPlugin['jailbroken'], isFalse);
      expect(missingPlugin['error'], 'iOS host channel is unavailable');
    });
  });

  group('Android telemetry', () {
    test('unsupported platform returns an empty map without invoking native code', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      var called = false;
      mockHandler((_) async {
        called = true;
        return <String, Object?>{'ramUsedGb': 1.0};
      });

      expect(await HostPlatformBridge.getAndroidTelemetry(), isEmpty);
      expect(called, isFalse);
    });

    test('returns native telemetry when available', () async {
      mockHandler((call) async {
        expect(call.method, 'getDeviceTelemetry');
        return <String, Object?>{
          'ramUsedGb': 2.5,
          'batteryPercent': 87,
        };
      });

      expect(
        await HostPlatformBridge.getAndroidTelemetry(),
        <String, Object?>{'ramUsedGb': 2.5, 'batteryPercent': 87},
      );
    });

    test('platform and missing-plugin errors return an empty map', () async {
      mockHandler((_) async => throw PlatformException(code: 'unavailable'));
      expect(await HostPlatformBridge.getAndroidTelemetry(), isEmpty);

      mockHandler((_) async => throw MissingPluginException());
      expect(await HostPlatformBridge.getAndroidTelemetry(), isEmpty);
    });
  });

  group('keep screen on', () {
    test('unsupported platform is a no-op', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      var called = false;
      mockHandler((_) async {
        called = true;
        return null;
      });

      await HostPlatformBridge.setKeepScreenOn(true);
      expect(called, isFalse);
    });

    test('Android sends the enabled flag', () async {
      MethodCall? received;
      mockHandler((call) async {
        received = call;
        return null;
      });

      await HostPlatformBridge.setKeepScreenOn(true);
      expect(received?.method, 'setKeepScreenOn');
      expect(received?.arguments, <String, Object?>{'enabled': true});
    });

    test('native errors do not break session shutdown', () async {
      mockHandler((_) async => throw PlatformException(code: 'detached'));
      await expectLater(HostPlatformBridge.setKeepScreenOn(false), completes);

      mockHandler((_) async => throw MissingPluginException());
      await expectLater(HostPlatformBridge.setKeepScreenOn(false), completes);
    });
  });

  group('accessibility', () {
    test('unsupported platform reports disabled', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      var called = false;
      mockHandler((_) async {
        called = true;
        return true;
      });

      expect(await HostPlatformBridge.isAccessibilityEnabled(), isFalse);
      expect(called, isFalse);
    });

    test('Android returns the native accessibility state', () async {
      mockHandler((call) async {
        expect(call.method, 'isAccessibilityEnabled');
        return true;
      });

      expect(await HostPlatformBridge.isAccessibilityEnabled(), isTrue);
    });

    test('native accessibility errors safely report disabled', () async {
      mockHandler((_) async => throw PlatformException(code: 'unavailable'));
      expect(await HostPlatformBridge.isAccessibilityEnabled(), isFalse);

      mockHandler((_) async => throw MissingPluginException());
      expect(await HostPlatformBridge.isAccessibilityEnabled(), isFalse);
    });

    test('opening accessibility settings is rejected off Android', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      await expectLater(
        HostPlatformBridge.openAccessibilitySettings(),
        throwsA(isA<UnsupportedError>()),
      );
    });

    test('Android opens accessibility settings through the native channel', () async {
      MethodCall? received;
      mockHandler((call) async {
        received = call;
        return null;
      });

      await HostPlatformBridge.openAccessibilitySettings();
      expect(received?.method, 'openAccessibilitySettings');
    });
  });

  group('screen capture controls', () {
    test('unsupported platform refuses capture and stop is a no-op', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      var called = false;
      mockHandler((_) async {
        called = true;
        return true;
      });

      expect(await HostPlatformBridge.requestScreenCapture(), isFalse);
      await HostPlatformBridge.stopScreenCapture();
      expect(called, isFalse);
    });

    test('Android returns the system-consent result', () async {
      mockHandler((call) async {
        expect(call.method, 'requestScreenCapture');
        return true;
      });

      expect(await HostPlatformBridge.requestScreenCapture(), isTrue);

      mockHandler((_) async => false);
      expect(await HostPlatformBridge.requestScreenCapture(), isFalse);
    });

    test('Android stops MediaProjection through the native channel', () async {
      MethodCall? received;
      mockHandler((call) async {
        received = call;
        return null;
      });

      await HostPlatformBridge.stopScreenCapture();
      expect(received?.method, 'stopScreenCapture');
    });
  });

  group('remote input controls', () {
    test('unsupported platform refuses gestures and global actions', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      var calls = 0;
      mockHandler((_) async {
        calls++;
        return true;
      });

      expect(
        await HostPlatformBridge.dispatchGesture(
          action: 'tap',
          x: 0.5,
          y: 0.5,
        ),
        isFalse,
      );
      expect(await HostPlatformBridge.performGlobalAction('back'), isFalse);
      expect(await HostPlatformBridge.setFocusedText('hello'), isFalse);
      expect(calls, 0);
    });

    test('Android forwards normalized gesture parameters unchanged', () async {
      MethodCall? received;
      mockHandler((call) async {
        received = call;
        return true;
      });

      expect(
        await HostPlatformBridge.dispatchGesture(
          action: 'swipe',
          x: 0.1,
          y: 0.2,
          endX: 0.8,
          endY: 0.9,
          durationMs: 400,
        ),
        isTrue,
      );
      expect(received?.method, 'dispatchGesture');
      expect(
        Map<String, Object?>.from(received!.arguments as Map),
        <String, Object?>{
          'action': 'swipe',
          'x': 0.1,
          'y': 0.2,
          'endX': 0.8,
          'endY': 0.9,
          'durationMs': 400,
        },
      );
    });

    test('Android forwards allow-listed global action and focused text', () async {
      final calls = <MethodCall>[];
      mockHandler((call) async {
        calls.add(call);
        return true;
      });

      expect(await HostPlatformBridge.performGlobalAction('back'), isTrue);
      expect(await HostPlatformBridge.setFocusedText('Hydra test'), isTrue);
      expect(calls.map((call) => call.method), <String>[
        'performGlobalAction',
        'setFocusedText',
      ]);
      expect(calls.first.arguments, <String, Object?>{'action': 'back'});
      expect(calls.last.arguments, <String, Object?>{'text': 'Hydra test'});
    });
  });

  group('native file picker', () {
    test('unsupported platform and user cancellation return null', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      var called = false;
      mockHandler((_) async {
        called = true;
        return null;
      });

      expect(await HostPlatformBridge.pickUploadFile(), isNull);
      expect(called, isFalse);

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(await HostPlatformBridge.pickUploadFile(), isNull);
      expect(called, isTrue);
    });

    test('valid staged file is converted into HydraPickedFile', () async {
      mockHandler((call) async {
        expect(call.method, 'pickUploadFile');
        return <String, Object?>{
          'name': 'payload.bin',
          'path': '/tmp/payload.bin',
          'size': 4096,
        };
      });

      final picked = await HostPlatformBridge.pickUploadFile();
      expect(picked, isA<HydraPickedFile>());
      expect(picked?.name, 'payload.bin');
      expect(picked?.path, '/tmp/payload.bin');
      expect(picked?.size, 4096);
    });

    test('empty path and negative size are rejected', () async {
      mockHandler((_) async => <String, Object?>{
        'name': 'payload.bin',
        'path': '',
        'size': 10,
      });
      await expectLater(
        HostPlatformBridge.pickUploadFile(),
        throwsA(isA<FormatException>()),
      );

      mockHandler((_) async => <String, Object?>{
        'name': 'payload.bin',
        'path': '/tmp/payload.bin',
        'size': -1,
      });
      await expectLater(
        HostPlatformBridge.pickUploadFile(),
        throwsA(isA<FormatException>()),
      );
    });

    test('temporary staging cleanup is safe when plugin is absent', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      var called = false;
      mockHandler((_) async {
        called = true;
        throw PlatformException(code: 'should_not_be_called');
      });
      await HostPlatformBridge.clearPickedFileTemp();
      expect(called, isFalse);

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      mockHandler((_) async => throw PlatformException(code: 'cleanup_failed'));
      await expectLater(HostPlatformBridge.clearPickedFileTemp(), completes);

      mockHandler((_) async => throw MissingPluginException());
      await expectLater(HostPlatformBridge.clearPickedFileTemp(), completes);
    });
  });

  group('downloads directory', () {
    test('unsupported platform throws UnsupportedError', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      await expectLater(
        HostPlatformBridge.downloadsDirectory(),
        throwsA(isA<UnsupportedError>()),
      );
    });

    test('Android returns a valid native path', () async {
      mockHandler((call) async {
        expect(call.method, 'downloadsDirectory');
        return '/storage/emulated/0/Android/data/blackhydra/Downloads';
      });

      expect(
        await HostPlatformBridge.downloadsDirectory(),
        '/storage/emulated/0/Android/data/blackhydra/Downloads',
      );
    });

    test('null and empty native paths are rejected', () async {
      mockHandler((_) async => null);
      await expectLater(
        HostPlatformBridge.downloadsDirectory(),
        throwsA(isA<StateError>()),
      );

      mockHandler((_) async => '');
      await expectLater(
        HostPlatformBridge.downloadsDirectory(),
        throwsA(isA<StateError>()),
      );
    });
  });
}
