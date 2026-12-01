import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:cryptography/cryptography.dart';

import 'host_platform_bridge.dart';
import 'windows_native_input.dart';
import 'host_telemetry.dart';

class _CommandResult {
  const _CommandResult(this.ok, this.message, {this.value});
  final bool ok;
  final String message;
  final String? value;
}

class _ProcessOutcome {
  const _ProcessOutcome(
    this.exitCode,
    this.stdout,
    this.stderr, {
    this.timedOut = false,
  });
  final int exitCode;
  final List<int> stdout;
  final String stderr;
  final bool timedOut;
}

/// Runs a child process with a hard wall-clock limit and kills it on timeout.
Future<_ProcessOutcome> _runBoundedProcess(
  String executable,
  List<String> arguments, {
  Duration timeout = const Duration(seconds: 3),
  bool runInShell = false,
  Map<String, String>? environment,
}) async {
  final process = await Process.start(
    executable,
    arguments,
    runInShell: runInShell,
    environment: environment,
  );
  final stdoutFuture = process.stdout.fold<List<int>>(
    <int>[],
    (all, part) => all..addAll(part),
  );
  final stderrFuture = utf8.decoder.bind(process.stderr).join();
  final exitFuture = process.exitCode;
  final finished = Completer<bool>();
  final timer = Timer(timeout, () {
    if (!finished.isCompleted) finished.complete(true);
  });
  exitFuture.then((_) {
    if (!finished.isCompleted) finished.complete(false);
  });
  final timedOut = await finished.future;
  timer.cancel();
  if (timedOut) {
    // Process.kill() maps to the native hard-stop operation on Windows; the
    // explicit POSIX signals are used only where their semantics are defined.
    try {
      if (Platform.isWindows) {
        process.kill();
      } else {
        process.kill(ProcessSignal.sigterm);
      }
    } on Object {
      process.kill();
    }
    try {
      await exitFuture.timeout(const Duration(milliseconds: 350));
    } on TimeoutException {
      // Some graphical capture utilities ignore SIGTERM; forcefully stop them.
      try {
        if (Platform.isWindows) {
          process.kill();
        } else {
          process.kill(ProcessSignal.sigkill);
        }
      } on Object {
        process.kill();
      }
      await exitFuture.timeout(const Duration(seconds: 1), onTimeout: () => -1);
    }
  }
  final exitCode = await exitFuture.timeout(
    const Duration(seconds: 1),
    onTimeout: () => -1,
  );
  final stdout = await stdoutFuture.timeout(
    const Duration(seconds: 1),
    onTimeout: () => <int>[],
  );
  final stderr = await stderrFuture.timeout(
    const Duration(seconds: 1),
    onTimeout: () => '',
  );
  return _ProcessOutcome(exitCode, stdout, stderr, timedOut: timedOut);
}

/// Image work deliberately runs in a worker isolate. The original source
/// dimensions travel alongside the resized JPEG so Direct mode can map touches
/// back to the desktop's coordinate space.
(int, int) _readImageDimensions(Uint8List bytes) {
  if (bytes.length >= 24 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47) {
    final data = ByteData.sublistView(bytes);
    return (data.getUint32(16), data.getUint32(20));
  }
  if (bytes.length >= 4 && bytes[0] == 0xFF && bytes[1] == 0xD8) {
    var offset = 2;
    while (offset + 9 < bytes.length) {
      if (bytes[offset] != 0xFF) {
        offset++;
        continue;
      }
      while (offset < bytes.length && bytes[offset] == 0xFF) {
        offset++;
      }
      if (offset >= bytes.length) break;
      final marker = bytes[offset++];
      if (marker == 0xD9 || marker == 0xDA) break;
      if (offset + 2 > bytes.length) break;
      final segmentLength = (bytes[offset] << 8) | bytes[offset + 1];
      if (segmentLength < 2 || offset + segmentLength > bytes.length) break;
      if ({
        0xC0,
        0xC1,
        0xC2,
        0xC3,
        0xC5,
        0xC6,
        0xC7,
        0xC9,
        0xCA,
        0xCB,
        0xCD,
        0xCE,
        0xCF,
      }.contains(marker)) {
        final height = (bytes[offset + 3] << 8) | bytes[offset + 4];
        final width = (bytes[offset + 5] << 8) | bytes[offset + 6];
        return (width, height);
      }
      offset += segmentLength;
    }
  }
  return (0, 0);
}

Future<bool> _convertKWinRawToJpegInBackground(
  String rawPath,
  String jpegPath,
  int width,
  int height,
  String pixelFormat,
) async {
  final converted = await _runBoundedProcess('ffmpeg', <String>[
    '-y',
    '-hide_banner',
    '-loglevel',
    'error',
    '-f',
    'rawvideo',
    '-pixel_format',
    pixelFormat,
    '-video_size',
    '${width}x$height',
    '-i',
    rawPath,
    '-frames:v',
    '1',
    '-q:v',
    '8',
    jpegPath,
  ], timeout: const Duration(seconds: 3));
  return !converted.timedOut &&
      converted.exitCode == 0 &&
      await File(jpegPath).exists() &&
      await File(jpegPath).length() > 0;
}

Future<String> _prepareFrameForWire(
  Uint8List sourceBytes,
  String sourceMimeType,
) async {
  final dimensions = _readImageDimensions(sourceBytes);
  final temp = await Directory.systemTemp.createTemp('black-hydra-frame-');
  try {
    final input = File('${temp.path}${Platform.pathSeparator}input.bin');
    final output = File('${temp.path}${Platform.pathSeparator}frame.jpg');
    await input.writeAsBytes(sourceBytes, flush: true);
    try {
      final result = await _runBoundedProcess('ffmpeg', <String>[
        '-y',
        '-hide_banner',
        '-loglevel',
        'error',
        '-i',
        input.path,
        '-vf',
        'scale=1280:1280:force_original_aspect_ratio=decrease',
        '-frames:v',
        '1',
        '-q:v',
        '8',
        '-f',
        'image2',
        output.path,
      ], timeout: const Duration(seconds: 3));
      if (!result.timedOut && result.exitCode == 0 && await output.exists()) {
        final compressed = await output.readAsBytes();
        if (compressed.isNotEmpty && compressed.length <= 5 * 1024 * 1024) {
          return jsonEncode(<String, Object?>{
            'type': 'frame',
            'mime': 'image/jpeg',
            'data': base64Encode(compressed),
            'width': dimensions.$1,
            'height': dimensions.$2,
            'at': DateTime.now().toIso8601String(),
          });
        }
      }
    } on Object {
      // ffmpeg is optional. Already-compressed Android frames may pass through.
    }
    if (sourceBytes.length > 5 * 1024 * 1024) {
      throw StateError(
        'Кадр больше 5 МиБ, а сжатие недоступно. Установи ffmpeg на хосте.',
      );
    }
    return jsonEncode(<String, Object?>{
      'type': 'frame',
      'mime': sourceMimeType,
      'data': base64Encode(sourceBytes),
      'width': dimensions.$1,
      'height': dimensions.$2,
      'at': DateTime.now().toIso8601String(),
    });
  } finally {
    try {
      await temp.delete(recursive: true);
    } on Object {
      // Best-effort temporary file cleanup.
    }
  }
}

class HydraHostLogEntry {
  const HydraHostLogEntry(this.time, this.message, {this.level = 'info'});

  final DateTime time;
  final String message;
  final String level;

  String get timeLabel {
    final local = time.toLocal();
    return '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}:${local.second.toString().padLeft(2, '0')}';
  }
}

/// Token-protected HTTP + WebSocket host node.
///
/// Token-protected host node with allow-listed desktop controls, clipboard and
/// atomic file transfer. An optional emergency shell is separately disabled by
/// default, requires a PBKDF2-verified master password, runs as the app user,
/// enforces output/time limits, and is never elevated.
class HydraHostServer extends ChangeNotifier {
  HydraHostServer({Directory? dropDirectory})
    : _providedDropDirectory = dropDirectory;

  final Directory? _providedDropDirectory;
  Directory? _resolvedDropDirectory;
  HttpServer? _server;
  final Set<WebSocket> _clients = <WebSocket>{};
  final Set<String> _uploadsInProgress = <String>{};
  Process? _xclipClipboardOwner;
  final List<HydraHostLogEntry> _logs = <HydraHostLogEntry>[];
  final Stopwatch _uptime = Stopwatch();
  final HydraHostTelemetryCollector _telemetryCollector =
      HydraHostTelemetryCollector();
  Map<String, Object?> _telemetryMetrics = const <String, Object?>{};
  Future<void>? _telemetryRefreshFuture;
  Timer? _telemetryTimer;
  Timer? _logNotifyTimer;
  Timer? _desktopCaptureTimer;
  bool _telemetryBroadcastInProgress = false;
  bool _isCapturingFrame = false;
  bool _remoteTerminalEnabled = false;
  List<int>? _terminalPasswordSalt;
  List<int>? _terminalPasswordHash;
  DateTime? _terminalCooldownUntil;
  int _terminalFailedAttempts = 0;
  final Map<WebSocket, Process> _terminalProcesses = <WebSocket, Process>{};
  String? _savedOutputName;
  String? _savedOutputMode;
  String? _savedOutputRotation;
  StreamSubscription<HydraScreenFrame>? _androidFrameSubscription;
  StreamSubscription<HydraCaptureStatus>? _androidCaptureStatusSubscription;
  String? _token;
  bool _captureEnabled = false;
  bool _allowLanBinding = true;
  bool _disposed = false;

  bool get isRunning => _server != null;
  bool get captureEnabled => _captureEnabled;
  bool get remoteTerminalEnabled => _remoteTerminalEnabled;
  String? get token => _token;
  int get port => _server?.port ?? 0;
  int get clientCount => _clients.length;
  String get hostName => Platform.localHostname;
  String? get dropDirectoryPath => _resolvedDropDirectory?.path;
  String get operatingSystem => Platform.operatingSystem;
  Duration get uptime => _uptime.elapsed;
  List<HydraHostLogEntry> get logs => List.unmodifiable(_logs);

  Future<void> start({int port = 8088, bool allowLan = true}) async {
    if (isRunning) throw StateError('Узел BLACK HYDRA уже запущен.');
    if (Platform.isIOS) {
      final jailbreak = await HostPlatformBridge.checkIOSJailbreak();
      if (jailbreak['jailbroken'] != true) {
        throw UnsupportedError(
          'На обычной iOS режим сервера BLACK HYDRA недоступен. Используй Клиент; для хостинга требуется совместимое jailbreak-окружение.',
        );
      }
    }
    if (port < 0 || port > 65535)
      throw ArgumentError.value(
        port,
        'port',
        'Допустим порт 0–65535; 0 выбирает свободный порт автоматически.',
      );
    _resolvedDropDirectory = await _resolveDropDirectory();
    await _resolvedDropDirectory!.create(recursive: true);
    final generatedToken = _generateToken();
    final address = allowLan
        ? InternetAddress.anyIPv4
        : InternetAddress.loopbackIPv4;
    final server = await HttpServer.bind(
      address,
      port,
      shared: false,
      backlog: 64,
    );
    // Large transfers may legitimately be idle while a client waits for a
    // mobile/WAN link to recover. Resumability is handled at the application
    // layer; don't let HttpServer's default keep-alive idle timeout kill it.
    server.idleTimeout = null;
    _server = server;
    _token = generatedToken;
    _allowLanBinding = allowLan;
    _uptime
      ..reset()
      ..start();
    _addLog(
      'Узел запущен на ${allowLan ? 'всех IPv4-интерфейсах' : 'localhost'}:${server.port}.',
      level: 'success',
    );
    server.listen(
      (request) {
        unawaited(_handleRequestGuarded(request));
      },
      onError: (Object error, StackTrace stack) {
        _addLog('Ошибка HTTP-сервера: $error', level: 'error');
      },
      onDone: () => _addLog('HTTP-сервер остановлен.'),
      cancelOnError: false,
    );
    _telemetryTimer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => unawaited(_broadcastTelemetry()),
    );
    notifyListeners();
  }

  Future<void> stop() async {
    final wasActive =
        _server != null ||
        _captureEnabled ||
        _clients.isNotEmpty ||
        _remoteTerminalEnabled;
    if (!wasActive) return;
    _desktopCaptureTimer?.cancel();
    _desktopCaptureTimer = null;
    if (_savedOutputName != null &&
        _savedOutputMode != null &&
        Platform.isLinux) {
      final restoreResult = await restoreOriginalResolution();
      if (!restoreResult.ok) {
        _addLog(
          'Не удалось автоматически восстановить разрешение при остановке: ${restoreResult.message}',
          level: 'warning',
        );
      }
    }
    for (final process in _terminalProcesses.values) {
      process.kill();
    }
    _terminalProcesses.clear();
    _remoteTerminalEnabled = false;
    _terminalPasswordSalt = null;
    _terminalPasswordHash = null;
    _xclipClipboardOwner?.kill();
    _xclipClipboardOwner = null;
    _captureEnabled = false;
    await _androidFrameSubscription?.cancel();
    _androidFrameSubscription = null;
    if (HostPlatformBridge.isSupported) {
      try {
        await HostPlatformBridge.stopScreenCapture();
      } on Object {
        // The user may already have stopped the projection in Android UI.
      }
    }
    await _androidCaptureStatusSubscription?.cancel();
    _androidCaptureStatusSubscription = null;
    _telemetryTimer?.cancel();
    _telemetryTimer = null;
    for (final client in _clients.toList()) {
      try {
        await client.close(WebSocketStatus.goingAway, 'Host stopped');
      } on Object {
        client.close();
      }
    }
    _clients.clear();
    if (HostPlatformBridge.supportsKeepScreenOn)
      unawaited(HostPlatformBridge.setKeepScreenOn(false));
    final server = _server;
    _server = null;
    _token = null;
    _uptime.stop();
    if (server != null) await server.close(force: true);
    _addLog('Узел остановлен; токен аннулирован.', level: 'warning');
    if (!_disposed) notifyListeners();
  }

  /// Enables explicit screen sharing. Desktop capture is opt-in and runs a
  /// platform screenshot utility. Android always requires the OS MediaProjection
  /// consent dialog before frames are available.
  Future<bool> setScreenCaptureEnabled(bool enabled) async {
    if (!isRunning) throw StateError('Сначала запусти узел.');
    if (!enabled) {
      _desktopCaptureTimer?.cancel();
      _desktopCaptureTimer = null;
      _captureEnabled = false;
      await _androidFrameSubscription?.cancel();
      _androidFrameSubscription = null;
      if (HostPlatformBridge.isSupported) {
        await HostPlatformBridge.stopScreenCapture();
        await _androidCaptureStatusSubscription?.cancel();
        _androidCaptureStatusSubscription = null;
      }
      _broadcastJson({'type': 'capture_status', 'enabled': false});
      _addLog('Захват экрана выключен.');
      notifyListeners();
      return false;
    }

    if (HostPlatformBridge.isSupported) {
      _androidFrameSubscription ??= HostPlatformBridge.screenFrames.listen(
        (frame) => _broadcastFrame(frame.bytes, frame.mimeType),
        onError: (Object error) =>
            _addLog('Поток кадров Android: $error', level: 'error'),
      );
      _androidCaptureStatusSubscription ??= HostPlatformBridge.captureStatuses
          .listen(
            (status) {
              _captureEnabled = status.active;
              _broadcastJson({
                'type': 'capture_status',
                'enabled': status.active,
                'message': status.message,
              });
              if (status.active) {
                _addLog(
                  status.message ?? 'Android MediaProjection активен.',
                  level: 'success',
                );
              } else if (status.message != null && status.message!.isNotEmpty) {
                _addLog(status.message!, level: 'warning');
              }
              if (!_disposed) notifyListeners();
            },
            onError: (Object error) =>
                _addLog('Статус MediaProjection: $error', level: 'error'),
          );
      final granted = await HostPlatformBridge.requestScreenCapture();
      if (!granted) {
        await _androidFrameSubscription?.cancel();
        _androidFrameSubscription = null;
        await _androidCaptureStatusSubscription?.cancel();
        _androidCaptureStatusSubscription = null;
        _addLog(
          'Пользователь не разрешил захват экрана Android или служба не смогла запуститься.',
          level: 'warning',
        );
        return false;
      }
      _captureEnabled = true;
      _addLog(
        'Android MediaProjection разрешён пользователем.',
        level: 'success',
      );
    } else if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      _captureEnabled = true;
      _desktopCaptureTimer?.cancel();
      await _captureDesktopFrame();
      if (!_captureEnabled) return false;
      _scheduleNextDesktopCapture();
      _addLog(
        'Захват экрана ПК включён. После каждого кадра выдерживается пауза 3 секунды.',
        level: 'success',
      );
    } else {
      throw UnsupportedError('Захват экрана на этой платформе не реализован.');
    }
    _broadcastJson({'type': 'capture_status', 'enabled': true});
    notifyListeners();
    return true;
  }

  Future<List<String>> localAccessUrls() async {
    final activePort = port;
    final secret = _token;
    if (activePort == 0 || secret == null) return const [];
    if (!_allowLanBinding) {
      final local = localLoopbackUrl;
      return local == null ? const [] : [local];
    }
    final addresses = <String>{};
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.IPv4,
      );
      for (final interface in interfaces) {
        for (final address in interface.addresses) {
          if (!address.isLoopback && !address.isLinkLocal)
            addresses.add(address.address);
        }
      }
    } on SocketException catch (error) {
      _addLog('Не удалось получить LAN-адреса: $error', level: 'warning');
    }
    if (addresses.isEmpty) addresses.add('127.0.0.1');
    return addresses
        .map((ip) => 'http://$ip:$activePort/?token=$secret')
        .toList()
      ..sort();
  }

  String? get localLoopbackUrl {
    final secret = _token;
    if (secret == null || port == 0) return null;
    return 'http://127.0.0.1:$port/?token=$secret';
  }

  Future<void> _handleRequestGuarded(HttpRequest request) async {
    try {
      await _handleRequest(request);
    } on Object catch (error, stackTrace) {
      final diagnostic =
          'Необработанная ошибка HTTP-запроса: $error\n$stackTrace';

      _addLog(diagnostic, level: 'error');
      stderr.writeln('BLACK HYDRA HTTP HANDLER ERROR:\n$diagnostic');

      final response = request.response;
      try {
        response
          ..statusCode = HttpStatus.internalServerError
          ..headers.contentType = ContentType.text
          ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
          ..write('500 Internal Server Error');
        await response.close();
      } on Object catch (closeError, closeStack) {
        stderr.writeln(
          'BLACK HYDRA HTTP RESPONSE ERROR: $closeError\n$closeStack',
        );
      }
    }
  }

  Future<void> _handleRequest(HttpRequest request) async {
    if (!_isAuthorized(request)) {
      final response = request.response;
      response
        ..statusCode = HttpStatus.forbidden
        ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
        ..headers.contentType = ContentType.text
        ..write('403 Forbidden');
      await response.close();
      _addLog(
        'Отклонён запрос без действительного токена: ${request.method} ${request.uri.path}',
        level: 'warning',
      );
      return;
    }

    if (request.method == 'GET' && request.uri.path == '/ws') {
      try {
        final socket = await WebSocketTransformer.upgrade(request);
        _acceptClient(socket);
      } on Object catch (error) {
        _addLog('WebSocket upgrade error: $error', level: 'error');
        request.response
          ..statusCode = HttpStatus.badRequest
          ..write('WebSocket upgrade failed')
          ..close();
      }
      return;
    }

    if (request.method == 'GET' &&
        (request.uri.path == '/' || request.uri.path == '/index.html')) {
      final response = request.response;
      response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.html
        ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
        ..headers.set('X-Content-Type-Options', 'nosniff')
        ..headers.set('Referrer-Policy', 'no-referrer')
        ..write(_panelHtml);
      await response.close();
      return;
    }

    if (request.method == 'GET' && request.uri.path == '/api/telemetry') {
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
        ..write(jsonEncode(_telemetry()))
        ..close();
      return;
    }

    if (request.method == 'GET' && request.uri.path == '/api/files') {
      await _handleListFiles(request);
      return;
    }
    if (request.method == 'GET' && request.uri.path == '/api/upload/status') {
      await _handleUploadStatus(request);
      return;
    }
    if (request.method == 'POST' && request.uri.path == '/api/upload') {
      await _handleUpload(request);
      return;
    }
    if (request.method == 'DELETE' && request.uri.path == '/api/upload') {
      await _handleCancelUpload(request);
      return;
    }
    if (request.method == 'GET' && request.uri.path == '/api/download') {
      await _handleDownload(request);
      return;
    }

    request.response
      ..statusCode = HttpStatus.notFound
      ..write('404 Not Found')
      ..close();
  }

  bool _isAuthorized(HttpRequest request) {
    final expected = _token;
    if (expected == null || expected.isEmpty) return false;
    final header = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
    final bearer = header.toLowerCase().startsWith('bearer ')
        ? header.substring(7).trim()
        : '';
    final customHeader = request.headers.value('X-Black-Hydra-Token') ?? '';
    final supplied = bearer.isNotEmpty
        ? bearer
        : (customHeader.isNotEmpty
              ? customHeader
              : (request.uri.queryParameters['token'] ?? ''));
    return _constantTimeEquals(supplied, expected);
  }

  bool _constantTimeEquals(String a, String b) {
    final left = utf8.encode(a);
    final right = utf8.encode(b);
    var difference = left.length ^ right.length;
    final length = max(left.length, right.length);
    for (var index = 0; index < length; index++) {
      final x = index < left.length ? left[index] : 0;
      final y = index < right.length ? right[index] : 0;
      difference |= x ^ y;
    }
    return difference == 0;
  }

  String _generateToken() {
    final random = Random.secure();
    return List<int>.generate(
      32,
      (_) => random.nextInt(256),
    ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  }

  void _acceptClient(WebSocket socket) {
    if (_clients.length >= 8) {
      socket.close(
        WebSocketStatus.policyViolation,
        'Maximum of 8 clients reached',
      );
      _addLog(
        'Отклонено подключение: достигнут лимит 8 клиентов.',
        level: 'warning',
      );
      return;
    }
    _clients.add(socket);
    _addLog('Подключился клиент ${socket.hashCode}.', level: 'success');
    if (HostPlatformBridge.supportsKeepScreenOn)
      unawaited(HostPlatformBridge.setKeepScreenOn(true));
    unawaited(_sendTelemetryToSocket(socket));
    // Preserve key-down/key-up and relative-mouse event ordering. Stream.listen
    // does not await async callbacks, so explicitly queue each client's work.
    var messageQueue = Future<void>.value();
    socket.listen(
      (dynamic message) {
        messageQueue = messageQueue.then<void>((_) async {
          try {
            await _handleClientMessage(socket, message);
          } on Object catch (error) {
            _addLog('Ошибка очереди команд клиента: $error', level: 'error');
          }
        });
      },
      onDone: () {
        _clients.remove(socket);
        _terminalProcesses.remove(socket)?.kill();
        if (_clients.isEmpty && HostPlatformBridge.supportsKeepScreenOn)
          unawaited(HostPlatformBridge.setKeepScreenOn(false));
        _addLog('Клиент ${socket.hashCode} отключился.');
        unawaited(_broadcastTelemetry());
        notifyListeners();
      },
      onError: (Object error) {
        _clients.remove(socket);
        _terminalProcesses.remove(socket)?.kill();
        if (_clients.isEmpty && HostPlatformBridge.supportsKeepScreenOn) {
          unawaited(HostPlatformBridge.setKeepScreenOn(false));
        }
        _addLog('Ошибка WebSocket клиента: $error', level: 'error');
        unawaited(_broadcastTelemetry());
        notifyListeners();
      },
      cancelOnError: true,
    );
    notifyListeners();
  }

  Future<void> _handleClientMessage(WebSocket socket, dynamic raw) async {
    if (raw is! String || raw.length > 1024 * 1024) {
      _sendTo(socket, {
        'type': 'error',
        'message': 'Сообщение должно быть JSON и не превышать 1 МиБ.',
      });
      return;
    }
    String? requestId;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) throw const FormatException('Ожидался JSON-объект.');
      final message = Map<String, dynamic>.from(decoded);
      requestId = message['requestId']?.toString();
      final type = message['type']?.toString() ?? '';
      switch (type) {
        case 'ping':
          _reply(socket, requestId, {
            'type': 'pong',
            'ok': true,
            'at': DateTime.now().toIso8601String(),
          });
          break;
        case 'key':
          final key = (message['key'] ?? '').toString();
          final down = message['down'] == true;
          if (!_allowedKeys.contains(key) &&
              !_allowedCharacters.contains(key)) {
            throw const FormatException('Клавиша отсутствует в белом списке.');
          }
          final result = await _injectKey(key, down);
          _addLog(
            'Клавиша $key ${down ? 'нажата' : 'отпущена'}: ${result.message}',
            level: result.ok ? 'success' : 'warning',
          );
          _reply(socket, requestId, {
            'type': 'ack',
            'event': 'key',
            'key': key,
            'ok': result.ok,
            'message': result.message,
          });
          break;
        case 'text':
          final text = (message['text'] ?? '').toString();
          if (text.isEmpty || text.length > 10000)
            throw const FormatException(
              'Текст должен содержать 1–10 000 символов.',
            );
          final result = await _injectText(text);
          _addLog(
            'Ввод текста (${text.length} символов): ${result.message}',
            level: result.ok ? 'success' : 'warning',
          );
          _reply(socket, requestId, {
            'type': 'ack',
            'event': 'text',
            'ok': result.ok,
            'message': result.message,
          });
          break;
        case 'clipboard_set':
          final text = (message['text'] ?? '').toString();
          if (text.length > 500000)
            throw const FormatException(
              'Буфер обмена превышает 500 000 символов.',
            );
          final result = await _writeClipboard(text);
          _addLog(
            'Буфер обмена обновлён (${text.length} символов): ${result.message}',
            level: result.ok ? 'success' : 'warning',
          );
          _reply(socket, requestId, {
            'type': 'ack',
            'event': 'clipboard_set',
            'ok': result.ok,
            'message': result.message,
          });
          break;
        case 'clipboard_get':
          final result = await _readClipboard();
          _addLog(
            'Клиент запросил содержимое буфера обмена.',
            level: result.ok ? 'success' : 'warning',
          );
          _reply(socket, requestId, {
            'type': 'clipboard_data',
            'ok': result.ok,
            'text': result.value ?? '',
            'message': result.message,
          });
          break;
        case 'macro':
          final action = (message['action'] ?? '').toString();
          final result = await _executeMacro(action);
          _addLog(
            'Макрос $action: ${result.message}',
            level: result.ok ? 'success' : 'warning',
          );
          _reply(socket, requestId, {
            'type': 'macro_result',
            'action': action,
            'ok': result.ok,
            'message': result.message,
          });
          break;
        case 'mouse_move':
          final dx = ((message['dx'] as num?)?.toInt() ?? 0)
              .clamp(-2000, 2000)
              .toInt();
          final dy = ((message['dy'] as num?)?.toInt() ?? 0)
              .clamp(-2000, 2000)
              .toInt();
          final result = await _moveMouse(dx, dy);
          if (requestId != null) {
            _reply(socket, requestId, {
              'type': 'ack',
              'event': 'mouse_move',
              'ok': result.ok,
              'message': result.message,
            });
          } else if (!result.ok) {
            _addLog(
              'Движение мыши не выполнено: ${result.message}',
              level: 'warning',
            );
            _sendTo(socket, {
              'type': 'error',
              'event': 'mouse_move',
              'message': result.message,
            });
          }
          break;
        case 'mouse_move_absolute':
          final x = ((message['x'] as num?)?.toInt() ?? -1)
              .clamp(0, 50000)
              .toInt();
          final y = ((message['y'] as num?)?.toInt() ?? -1)
              .clamp(0, 50000)
              .toInt();
          if (message['x'] == null || message['y'] == null)
            throw const FormatException('Не заданы координаты курсора.');
          final result = await _moveMouseAbsolute(x, y);
          if (requestId != null) {
            _reply(socket, requestId, {
              'type': 'ack',
              'event': 'mouse_move_absolute',
              'ok': result.ok,
              'message': result.message,
            });
          } else if (!result.ok) {
            _sendTo(socket, {
              'type': 'error',
              'event': 'mouse_move_absolute',
              'message': result.message,
            });
          }
          break;
        case 'mouse_click':
          final button = (message['button'] ?? 'left').toString();
          if (!{'left', 'right', 'middle'}.contains(button))
            throw const FormatException('Недопустимая кнопка мыши.');
          final result = await _clickMouse(button);
          _addLog(
            'Щелчок мыши $button: ${result.message}',
            level: result.ok ? 'success' : 'warning',
          );
          _reply(socket, requestId, {
            'type': 'ack',
            'event': 'mouse_click',
            'ok': result.ok,
            'message': result.message,
          });
          break;
        case 'mouse_scroll':
          final delta = ((message['deltaY'] as num?)?.toInt() ?? 0)
              .clamp(-1200, 1200)
              .toInt();
          final result = await _scrollMouse(delta);
          if (requestId != null) {
            _reply(socket, requestId, {
              'type': 'ack',
              'event': 'mouse_scroll',
              'ok': result.ok,
              'message': result.message,
            });
          } else if (!result.ok) {
            _addLog(
              'Прокрутка мыши не выполнена: ${result.message}',
              level: 'warning',
            );
            _sendTo(socket, {
              'type': 'error',
              'event': 'mouse_scroll',
              'message': result.message,
            });
          }
          break;
        case 'gesture':
          await _handleGesture(socket, message);
          break;
        case 'global':
          await _handleGlobalAction(socket, message);
          break;
        case 'screen_resolution_apply':
          final width = (message['width'] as num?)?.toInt() ?? 0;
          final height = (message['height'] as num?)?.toInt() ?? 0;
          final orientation = (message['orientation'] ?? '').toString();
          final resolution = await applyPhoneResolution(
            width: width,
            height: height,
            orientation: orientation,
          );
          _reply(socket, requestId, {
            'type': 'resolution_result',
            'ok': resolution.ok,
            'message': resolution.message,
            'value': resolution.value,
          });
          break;
        case 'screen_resolution_restore':
          final resolution = await restoreOriginalResolution();
          _reply(socket, requestId, {
            'type': 'resolution_result',
            'ok': resolution.ok,
            'message': resolution.message,
          });
          break;
        case 'terminal_run':
          await _runRemoteTerminal(socket, requestId, message);
          break;
        default:
          throw const FormatException('Тип команды не поддерживается.');
      }
    } on Object catch (error) {
      _addLog('Некорректная команда клиента: $error', level: 'warning');
      _reply(socket, requestId, {
        'type': 'error',
        'ok': false,
        'message': error.toString(),
      });
    }
  }

  /// Enable or disable the remote shell explicitly from the host UI.
  /// The master password is held only in memory and never persisted.
  Future<void> configureRemoteTerminal({
    required bool enabled,
    String? masterPassword,
  }) async {
    if (enabled &&
        !Platform.isLinux &&
        !Platform.isWindows &&
        !Platform.isMacOS) {
      throw UnsupportedError(
        'Удалённый терминал доступен на Windows, Linux и macOS.',
      );
    }
    if (!enabled) {
      _remoteTerminalEnabled = false;
      _terminalPasswordSalt = null;
      _terminalPasswordHash = null;
      for (final process in _terminalProcesses.values) {
        process.kill();
      }
      _terminalProcesses.clear();
      _addLog('Удалённый терминал выключен.', level: 'warning');
      notifyListeners();
      return;
    }
    final password = masterPassword ?? '';
    if (password.length < 14 || password.length > 256) {
      throw ArgumentError(
        'Мастер-пароль терминала должен содержать 14–256 символов.',
      );
    }
    final random = Random.secure();
    final salt = List<int>.generate(16, (_) => random.nextInt(256));
    final derived = await Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: 210000,
      bits: 256,
    ).deriveKey(secretKey: SecretKey(utf8.encode(password)), nonce: salt);
    _terminalPasswordSalt = salt;
    _terminalPasswordHash = await derived.extractBytes();
    _terminalFailedAttempts = 0;
    _terminalCooldownUntil = null;
    _remoteTerminalEnabled = true;
    _addLog(
      'Удалённый терминал включён. Мастер-пароль сохранён только в памяти.',
      level: 'warning',
    );
    notifyListeners();
  }

  Future<bool> _verifyTerminalPassword(String password) async {
    final salt = _terminalPasswordSalt;
    final expected = _terminalPasswordHash;
    if (!_remoteTerminalEnabled || salt == null || expected == null)
      return false;
    final cooldown = _terminalCooldownUntil;
    if (cooldown != null && DateTime.now().isBefore(cooldown)) return false;
    final derived = await Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: 210000,
      bits: 256,
    ).deriveKey(secretKey: SecretKey(utf8.encode(password)), nonce: salt);
    final supplied = await derived.extractBytes();
    final same = _constantTimeBytesEqual(supplied, expected);
    if (same) {
      _terminalFailedAttempts = 0;
      return true;
    }
    _terminalFailedAttempts++;
    if (_terminalFailedAttempts >= 5) {
      _terminalCooldownUntil = DateTime.now().add(const Duration(minutes: 5));
      _terminalFailedAttempts = 0;
      _addLog(
        'Терминал: пять неверных мастер-паролей; пауза 5 минут.',
        level: 'error',
      );
    }
    return false;
  }

  bool _constantTimeBytesEqual(List<int> left, List<int> right) {
    var difference = left.length ^ right.length;
    final length = max(left.length, right.length);
    for (var index = 0; index < length; index++) {
      difference |=
          (index < left.length ? left[index] : 0) ^
          (index < right.length ? right[index] : 0);
    }
    return difference == 0;
  }

  Future<void> _runRemoteTerminal(
    WebSocket socket,
    String? requestId,
    Map<String, dynamic> message,
  ) async {
    void finish(bool ok, String text, {int? exitCode}) {
      _reply(socket, requestId, <String, Object?>{
        'type': 'terminal_complete',
        'ok': ok,
        'message': text,
        if (exitCode != null) 'exitCode': exitCode,
      });
    }

    if (!_remoteTerminalEnabled) {
      finish(false, 'Удалённый терминал выключен на хосте.');
      return;
    }
    final password = (message['masterPassword'] ?? '').toString();
    if (!await _verifyTerminalPassword(password)) {
      finish(false, 'Неверный мастер-пароль или временная блокировка.');
      _addLog(
        'Отклонён запуск терминала: неверный мастер-пароль.',
        level: 'warning',
      );
      return;
    }
    final command = (message['command'] ?? '').toString();
    if (command.trim().isEmpty ||
        command.length > 2048 ||
        command.contains('\u0000')) {
      finish(false, 'Команда должна содержать 1–2048 символов без NUL.');
      return;
    }
    if (Platform.isAndroid ||
        (!Platform.isLinux && !Platform.isWindows && !Platform.isMacOS)) {
      finish(false, 'Терминал доступен на Windows, Linux и macOS.');
      return;
    }
    if (_terminalProcesses.containsKey(socket)) {
      finish(false, 'У этого клиента уже выполняется команда.');
      return;
    }

    final executable = Platform.isWindows
        ? 'powershell.exe'
        : (Platform.isMacOS ? '/bin/zsh' : '/bin/bash');
    final arguments = Platform.isWindows
        ? <String>[
            '-NoLogo',
            '-NoProfile',
            '-NonInteractive',
            '-Command',
            command,
          ]
        : <String>['-lc', command];
    Process process;
    try {
      process = await Process.start(executable, arguments, runInShell: false);
    } on ProcessException catch (error) {
      finish(
        false,
        'Не удалось запустить пользовательский shell: ${error.message}',
      );
      return;
    }
    _terminalProcesses[socket] = process;
    _addLog(
      'Удалённый терминал запущен от имени текущего пользователя: ${command.substring(0, min(command.length, 100))}',
      level: 'warning',
    );

    var receivedBytes = 0;
    var outputLimitHit = false;
    void emitOutput(String stream, String chunk) {
      if (chunk.isEmpty || socket.closeCode != null) return;
      final bytes = utf8.encode(chunk).length;
      receivedBytes += bytes;
      if (receivedBytes > 256 * 1024) {
        if (!outputLimitHit) {
          outputLimitHit = true;
          process.kill();
          _sendTo(socket, <String, Object?>{
            'type': 'terminal_output',
            'stream': 'stderr',
            'text': '\n[BLACK HYDRA] Лимит вывода 256 КиБ превышен; процесс остановлен.\n',
            if (requestId != null) 'requestId': requestId,
          });
        }
        return;
      }
      _sendTo(socket, <String, Object?>{
        'type': 'terminal_output',
        'stream': stream,
        'text': chunk,
        if (requestId != null) 'requestId': requestId,
      });
    }

    final stdoutDone = Completer<void>();
    final stderrDone = Completer<void>();
    final stdoutSubscription = const Utf8Decoder(allowMalformed: true)
        .bind(process.stdout)
        .listen(
          (chunk) => emitOutput('stdout', chunk),
          onError: (Object error) =>
              emitOutput('stderr', '\nstdout stream error: $error\n'),
          onDone: () {
            if (!stdoutDone.isCompleted) stdoutDone.complete();
          },
          cancelOnError: false,
        );
    final stderrSubscription = const Utf8Decoder(allowMalformed: true)
        .bind(process.stderr)
        .listen(
          (chunk) => emitOutput('stderr', chunk),
          onError: (Object error) =>
              emitOutput('stderr', '\nstderr stream error: $error\n'),
          onDone: () {
            if (!stderrDone.isCompleted) stderrDone.complete();
          },
          cancelOnError: false,
        );

    var timedOut = false;
    var exitCode = -1;
    try {
      exitCode = await process.exitCode.timeout(
        const Duration(minutes: 2),
        onTimeout: () {
          timedOut = true;
          process.kill();
          return -1;
        },
      );
      await Future.wait<void>(<Future<void>>[
        stdoutDone.future,
        stderrDone.future,
      ]).timeout(const Duration(seconds: 5));
      final ok = exitCode == 0 && !timedOut && !outputLimitHit;
      final messageText = timedOut
          ? 'Команда остановлена по тайм-ауту 120 секунд.'
          : outputLimitHit
          ? 'Команда остановлена: превышен лимит вывода.'
          : 'Завершено с кодом $exitCode.';
      finish(ok, messageText, exitCode: exitCode);
      _addLog(
        'Терминальная команда завершена: $messageText',
        level: ok ? 'success' : 'warning',
      );
    } on TimeoutException {
      process.kill();
      finish(false, 'Потоки вывода не закрылись после завершения процесса.');
    } finally {
      await stdoutSubscription.cancel();
      await stderrSubscription.cancel();
      _terminalProcesses.remove(socket);
    }
  }

  Future<_CommandResult> applyPhoneResolution({
    required int width,
    required int height,
    required String orientation,
  }) async {
    if (!Platform.isLinux)
      return const _CommandResult(
        false,
        'Автоподстройка разрешения реализована только для Linux KDE Plasma.',
      );
    if (width < 480 || width > 7680 || height < 480 || height > 4320) {
      return const _CommandResult(
        false,
        'Разрешение вне поддерживаемого диапазона 480–7680 × 480–4320.',
      );
    }
    if (orientation != 'portrait' && orientation != 'landscape') {
      return const _CommandResult(
        false,
        'Ориентация должна быть portrait или landscape.',
      );
    }
    try {
      final result = await Process.run('kscreen-doctor', const [
        '-o',
      ], runInShell: false).timeout(const Duration(seconds: 5));
      if (result.exitCode != 0)
        return _fromProcess(result, 'kscreen-doctor -o');

      // KDE prints one Output block per connector. State lines (enabled and
      // connected) are separate from the header; each mode is `ID:WxH@Hz*`.
      // Strip ANSI colors before parsing because KScreen colorizes its output.
      final outputText = result.stdout.toString().replaceAll(
        RegExp(r'\x1B\[[0-?]*[ -/]*[@-~]'),
        '',
      );
      final outputHeaders = RegExp(
        r'^Output:\s*\d+\s+([^\s]+)[^\r\n]*',
        multiLine: true,
      ).allMatches(outputText).toList();
      String? outputName;
      String? currentModeId;
      String? currentRotation;
      String? selectedModeId;
      String? selectedModeLabel;
      String? selectedRotation;
      var selectedOutputPriority = 0;
      var bestScore = double.infinity;

      for (
        var outputIndex = 0;
        outputIndex < outputHeaders.length;
        outputIndex++
      ) {
        final header = outputHeaders[outputIndex];
        final blockStart = header.end;
        final blockEnd = outputIndex + 1 < outputHeaders.length
            ? outputHeaders[outputIndex + 1].start
            : outputText.length;
        final block = outputText.substring(blockStart, blockEnd);

        final disabled =
            RegExp(
              r'^\s*disabled\s*$',
              caseSensitive: false,
              multiLine: true,
            ).hasMatch(block) ||
            RegExp(
              r'^\s*Enabled:\s*(false|no|0)\s*$',
              caseSensitive: false,
              multiLine: true,
            ).hasMatch(block);
        final disconnected = RegExp(
          r'^\s*disconnected\s*$',
          caseSensitive: false,
          multiLine: true,
        ).hasMatch(block);
        if (disabled || disconnected) continue;

        final rotationMatch = RegExp(
          r'^\s*Rotation:\s*([a-z0-9]+)',
          caseSensitive: false,
          multiLine: true,
        ).firstMatch(block);
        final normalisedCurrentRotation = _normaliseKscreenRotation(
          rotationMatch?.group(1),
        );
        if (normalisedCurrentRotation == null) continue;

        final modeMatches = RegExp(
          r'([A-Za-z0-9._-]+):\s*(\d{3,5})x(\d{3,5})@([\d.]+)(\*)?(!)?',
        ).allMatches(block).toList();
        if (modeMatches.isEmpty) continue;
        final activeModes = modeMatches
            .where((match) => match.group(5) == '*')
            .toList();
        if (activeModes.isEmpty) continue;
        final activeMode = activeModes.first;
        final priorityMatch = RegExp(
          r'^\s*priority\s+(-?\d+)\s*$',
          caseSensitive: false,
          multiLine: true,
        ).firstMatch(block);
        final outputPriority = int.tryParse(priorityMatch?.group(1) ?? '') ?? 0;

        String? candidateModeId;
        String? candidateModeLabel;
        String? candidateRotation;
        var candidateScore = double.infinity;
        for (final modeMatch in modeMatches) {
          final modeId = modeMatch.group(1)!;
          final modeWidth = int.tryParse(modeMatch.group(2)!) ?? 0;
          final modeHeight = int.tryParse(modeMatch.group(3)!) ?? 0;
          if (modeWidth <= 0 || modeHeight <= 0) continue;
          final modeLabel = '${modeWidth}x${modeHeight}@${modeMatch.group(4)}';

          final wantsPortrait = orientation == 'portrait';
          final modeIsPortrait = modeHeight > modeWidth;
          final rotateLeft = wantsPortrait != modeIsPortrait;
          final effectiveWidth = rotateLeft ? modeHeight : modeWidth;
          final effectiveHeight = rotateLeft ? modeWidth : modeHeight;
          final widthError = (effectiveWidth - width).abs() / width;
          final heightError = (effectiveHeight - height).abs() / height;
          final modeAspect = effectiveWidth / effectiveHeight;
          final targetAspect = width / height;
          final score =
              widthError +
              heightError +
              (modeAspect - targetAspect).abs() * 2.0;
          if (score < candidateScore) {
            candidateScore = score;
            candidateModeId = modeId;
            candidateModeLabel = modeLabel;
            candidateRotation = rotateLeft ? 'left' : 'none';
          }
        }
        if (candidateModeId == null ||
            candidateModeLabel == null ||
            candidateRotation == null)
          continue;

        // KScreen assigns priority 1 to the primary output; smaller positive
        // values win. A zero priority means no explicit primary ordering, so
        // fall back to the best mode/aspect-ratio match in that case.
        final hasExplicitPriority = outputPriority > 0;
        final selectedHasExplicitPriority = selectedOutputPriority > 0;
        final preferredOutput = hasExplicitPriority
            ? (!selectedHasExplicitPriority ||
                  outputPriority < selectedOutputPriority)
            : (!selectedHasExplicitPriority && candidateScore < bestScore);
        if (preferredOutput) {
          selectedOutputPriority = outputPriority;
          bestScore = candidateScore;
          outputName = header.group(1)!;
          currentModeId = activeMode.group(1)!;
          currentRotation = normalisedCurrentRotation;
          selectedModeId = candidateModeId;
          selectedModeLabel = candidateModeLabel;
          selectedRotation = candidateRotation;
        }
      }

      if (outputName == null ||
          currentModeId == null ||
          currentRotation == null ||
          selectedModeId == null ||
          selectedModeLabel == null ||
          selectedRotation == null) {
        return const _CommandResult(
          false,
          'Не удалось определить подключённый активный выход и ID режима. Проверь вывод kscreen-doctor -o.',
        );
      }
      if (_savedOutputName == null) {
        _savedOutputName = outputName;
        _savedOutputMode = currentModeId;
        _savedOutputRotation = currentRotation;
      }

      final rotationResult = await Process.run('kscreen-doctor', <String>[
        'output.$outputName.rotation.$selectedRotation',
      ], runInShell: false).timeout(const Duration(seconds: 8));
      if (rotationResult.exitCode != 0)
        return _fromProcess(rotationResult, 'kscreen-doctor rotation');

      final modeResult = await Process.run('kscreen-doctor', <String>[
        'output.$outputName.mode.$selectedModeId',
      ], runInShell: false).timeout(const Duration(seconds: 8));
      if (modeResult.exitCode != 0) {
        // Restore the prior rotation if the requested mode cannot be applied.
        await Process.run('kscreen-doctor', <String>[
          'output.$outputName.rotation.$currentRotation',
        ], runInShell: false);
        return _fromProcess(modeResult, 'kscreen-doctor mode');
      }
      _addLog(
        'Разрешение изменено на $selectedModeLabel (ID $selectedModeId), поворот $selectedRotation, выход $outputName.',
        level: 'success',
      );
      return _CommandResult(
        true,
        'Применён режим $selectedModeLabel (ID $selectedModeId), ориентация $orientation, выход $outputName.',
        value: selectedModeId,
      );
    } on ProcessException catch (error) {
      return _CommandResult(
        false,
        'kscreen-doctor недоступен: ${error.message}',
      );
    } on TimeoutException {
      return const _CommandResult(false, 'kscreen-doctor не ответил вовремя.');
    }
  }

  String? _normaliseKscreenRotation(String? raw) {
    if (raw == null) return null;
    final value = raw.toLowerCase();
    const names = <String, String>{
      '1': 'none',
      '2': 'left',
      '4': 'inverted',
      '8': 'right',
      '16': 'flipped',
      '32': 'flipped90',
      '64': 'flipped180',
      '128': 'flipped270',
      'none': 'none',
      'normal': 'none',
      'left': 'left',
      'inverted': 'inverted',
      'right': 'right',
      'flipped': 'flipped',
      'flipped90': 'flipped90',
      'flipped180': 'flipped180',
      'flipped270': 'flipped270',
    };
    return names[value];
  }

  Future<_CommandResult> restoreOriginalResolution() async {
    final output = _savedOutputName;
    final mode = _savedOutputMode;
    final rotation = _savedOutputRotation;
    if (output == null || mode == null || rotation == null) {
      return const _CommandResult(false, 'Исходный режим ещё не сохранён.');
    }
    if (!Platform.isLinux)
      return const _CommandResult(
        false,
        'Восстановление через kscreen-doctor доступно только на Linux.',
      );
    final rotationResult = await _runProcess('kscreen-doctor', <String>[
      'output.$output.rotation.$rotation',
    ]);
    if (!rotationResult.ok) return rotationResult;
    final modeResult = await _runProcess('kscreen-doctor', <String>[
      'output.$output.mode.$mode',
    ]);
    if (modeResult.ok) {
      _addLog(
        'Исходное разрешение $mode и поворот $rotation восстановлены.',
        level: 'success',
      );
      _savedOutputName = null;
      _savedOutputMode = null;
      _savedOutputRotation = null;
    }
    return modeResult;
  }

  void _reply(WebSocket socket, String? requestId, Map<String, Object?> data) {
    _sendTo(socket, {...data, if (requestId != null) 'replyTo': requestId});
  }

  Future<_CommandResult> _injectKey(String key, bool down) async {
    if (HostPlatformBridge.isSupported) {
      return const _CommandResult(
        false,
        'На Android клавиатурный ввод поддерживается только в фокусируемых полях через Accessibility.',
      );
    }
    if (Platform.isLinux) {
      final code = _linuxKeyCode(key);
      if (code == null)
        return const _CommandResult(
          false,
          'Для этой клавиши нет безопасного Linux keycode.',
        );
      try {
        final result = await Process.run('ydotool', [
          'key',
          '$code:${down ? 1 : 0}',
        ]);
        return _fromProcess(result, 'ydotool');
      } on ProcessException {
        return const _CommandResult(
          false,
          'ydotool не найден или недоступен. Установи ydotool и настрой ydotoold/uinput для текущего пользователя.',
        );
      }
    }
    if (Platform.isWindows) {
      final vk = _windowsVirtualKey(key);
      if (vk == null)
        return const _CommandResult(
          false,
          'Для этой клавиши нет безопасного Windows VK-кода.',
        );
      try {
        HydraWindowsNativeInput.key(
          vk,
          down,
          forceExtended: key == 'NumpadEnter',
        );
        return const _CommandResult(
          true,
          'Клавиатурное событие отправлено через user32.dll.',
        );
      } on Object catch (error) {
        return _CommandResult(false, 'Win32 keybd_event: $error');
      }
    }
    if (Platform.isMacOS) {
      final keyCode = _macVirtualKey(key);
      if (keyCode == null)
        return const _CommandResult(
          false,
          'Для этой клавиши нет безопасного macOS virtual keycode.',
        );
      final script =
          '''
ObjC.import('CoreGraphics');
var event = \$.CGEventCreateKeyboardEvent(null, $keyCode, ${down ? 'true' : 'false'});
if (event.isNil()) throw new Error('CGEventCreateKeyboardEvent failed');
\$.CGEventPost(\$.kCGHIDEventTap, event);
''';
      return _runJxa(script, label: 'CoreGraphics keyboard');
    }
    return const _CommandResult(
      false,
      'Ввод клавиш доступен на Windows/Linux/macOS хосте.',
    );
  }

  Future<_CommandResult> _injectText(String text) async {
    if (HostPlatformBridge.isSupported) {
      final accepted = await HostPlatformBridge.setFocusedText(text);
      return _CommandResult(
        accepted,
        accepted
            ? 'Текст вставлен через Android Accessibility.'
            : 'Нет доступного поля ввода или Accessibility выключен.',
      );
    }
    if (Platform.isLinux) {
      try {
        final result = await Process.run('wtype', [text]);
        if (result.exitCode == 0)
          return const _CommandResult(true, 'Текст отправлен через wtype.');
      } on ProcessException {
        // Fallback to ydotool.
      }
      try {
        final result = await Process.run('ydotool', [
          'type',
          '--key-delay',
          '0',
          text,
        ]);
        return _fromProcess(result, 'ydotool type');
      } on ProcessException {
        return const _CommandResult(
          false,
          'Не найден wtype/ydotool. Установи один из инструментов и проверь доступ к uinput.',
        );
      }
    }
    if (Platform.isWindows) {
      final text64 = base64Encode(utf8.encode(text));
      return _runPowerShell('''
Add-Type -AssemblyName System.Windows.Forms
\$value = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$text64'))
Set-Clipboard -Value \$value
[System.Windows.Forms.SendKeys]::SendWait('^v')
''');
    }
    if (Platform.isMacOS) {
      final expression = _appleScriptTextExpression(text);
      return _runAppleScript(
        'tell application "System Events" to keystroke ($expression)',
        label: 'System Events keystroke',
      );
    }
    return const _CommandResult(
      false,
      'Ввод текста на этой ОС не поддерживается.',
    );
  }

  Future<_CommandResult> _writeClipboard(String text) async {
    if (HostPlatformBridge.isSupported) {
      await Clipboard.setData(ClipboardData(text: text));
      return const _CommandResult(true, 'Буфер обмена Android обновлён.');
    }
    if (Platform.isLinux) {
      final first = await _writeProcessStdin('wl-copy', const [], text);
      if (first.ok) return first;
      final fallback = await _writeXclipClipboard(text);
      return fallback.ok
          ? fallback
          : _CommandResult(
              false,
              'Не удалось записать буфер: ${first.message}; ${fallback.message}',
            );
    }
    if (Platform.isWindows) {
      final encoded = base64Encode(utf8.encode(text));
      return _runPowerShell('''
\$value = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$encoded'))
Set-Clipboard -Value \$value
''');
    }
    if (Platform.isMacOS) {
      return _writeProcessStdin('/usr/bin/pbcopy', const <String>[], text);
    }
    return const _CommandResult(
      false,
      'Буфер обмена на этой платформе не поддерживается.',
    );
  }

  /// xclip normally remains alive while it owns the X11 clipboard selection.
  /// Keep that process instead of incorrectly treating its expected lifetime
  /// as a timeout/failure.
  Future<_CommandResult> _writeXclipClipboard(String text) async {
    _xclipClipboardOwner?.kill();
    _xclipClipboardOwner = null;
    try {
      final process = await Process.start('xclip', const [
        '-selection',
        'clipboard',
        '-i',
      ], runInShell: false);
      _xclipClipboardOwner = process;
      final stderrFuture = utf8.decoder.bind(process.stderr).join();
      unawaited(utf8.decoder.bind(process.stdout).drain<void>());
      process.stdin.add(utf8.encode(text));
      await process.stdin.flush();
      await process.stdin.close();
      unawaited(
        process.exitCode.then((_) {
          if (identical(_xclipClipboardOwner, process))
            _xclipClipboardOwner = null;
        }),
      );
      try {
        final code = await process.exitCode.timeout(
          const Duration(milliseconds: 300),
        );
        if (identical(_xclipClipboardOwner, process))
          _xclipClipboardOwner = null;
        final stderr = await stderrFuture;
        return _CommandResult(
          code == 0,
          code == 0
              ? 'Буфер записан через xclip.'
              : 'xclip завершился с кодом $code: $stderr',
        );
      } on TimeoutException {
        return const _CommandResult(
          true,
          'xclip удерживает системное выделение буфера обмена.',
        );
      }
    } on ProcessException catch (error) {
      return _CommandResult(false, 'xclip: ${error.message}');
    } on Object catch (error) {
      return _CommandResult(false, 'Не удалось запустить xclip: $error');
    }
  }

  Future<_CommandResult> _readClipboard() async {
    if (HostPlatformBridge.isSupported) {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      return _CommandResult(
        true,
        'Буфер Android прочитан.',
        value: data?.text ?? '',
      );
    }
    if (Platform.isLinux) {
      try {
        final result = await Process.run('wl-paste', const ['--no-newline']);
        if (result.exitCode == 0)
          return _CommandResult(
            true,
            'Буфер прочитан через wl-paste.',
            value: result.stdout.toString(),
          );
      } on ProcessException {
        // xclip fallback
      }
      try {
        final result = await Process.run('xclip', const [
          '-selection',
          'clipboard',
          '-o',
        ]);
        if (result.exitCode == 0)
          return _CommandResult(
            true,
            'Буфер прочитан через xclip.',
            value: result.stdout.toString(),
          );
        return _CommandResult(
          false,
          'wl-paste/xclip завершились с ошибкой: ${result.stderr}',
        );
      } on ProcessException {
        return const _CommandResult(false, 'Не найден wl-paste или xclip.');
      }
    }
    if (Platform.isWindows) {
      final result = await Process.run(
        'powershell.exe',
        const [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          '[Console]::OutputEncoding = [System.Text.Encoding]::UTF8; Get-Clipboard -Raw',
        ],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      return _fromProcess(
        result,
        'Get-Clipboard',
        value: result.stdout.toString(),
      );
    }
    if (Platform.isMacOS) {
      try {
        final result = await Process.run(
          '/usr/bin/pbpaste',
          const <String>[],
          runInShell: false,
          stdoutEncoding: utf8,
          stderrEncoding: utf8,
        ).timeout(const Duration(seconds: 8));
        return _fromProcess(result, 'pbpaste', value: result.stdout.toString());
      } on ProcessException catch (error) {
        return _CommandResult(false, 'pbpaste: ${error.message}');
      } on TimeoutException {
        return const _CommandResult(
          false,
          'pbpaste не завершился за 8 секунд.',
        );
      }
    }
    return const _CommandResult(
      false,
      'Буфер обмена на этой платформе не поддерживается.',
    );
  }

  Future<_CommandResult> _writeProcessStdin(
    String executable,
    List<String> args,
    String text,
  ) async {
    Process? process;
    try {
      process = await Process.start(executable, args, runInShell: false);
      final stderrFuture = utf8.decoder.bind(process.stderr).join();
      final stdoutFuture = utf8.decoder.bind(process.stdout).join();
      process.stdin.write(text);
      await process.stdin.close();
      final exitCode = await process.exitCode.timeout(
        const Duration(seconds: 8),
      );
      final stderr = await stderrFuture;
      await stdoutFuture;
      return _CommandResult(
        exitCode == 0,
        exitCode == 0
            ? '$executable: OK'
            : '$executable exit $exitCode: $stderr',
      );
    } on ProcessException catch (error) {
      return _CommandResult(false, '$executable: ${error.message}');
    } on TimeoutException {
      process?.kill();
      return _CommandResult(
        false,
        '$executable не завершился за 8 секунд; процесс остановлен.',
      );
    }
  }

  Future<_CommandResult?> _restartLinuxSystemdUnit(RegExp matcher) async {
    if (!Platform.isLinux) return null;
    final failures = <String>[];
    for (final scope in <List<String>>[
      <String>['--user'],
      <String>[],
    ]) {
      final unitNames = <String>{};
      for (final listing in <List<String>>[
        <String>[
          ...scope,
          'list-units',
          '--all',
          '--type=service',
          '--no-legend',
          '--no-pager',
        ],
        <String>[
          ...scope,
          'list-unit-files',
          '--type=service',
          '--no-legend',
          '--no-pager',
        ],
      ]) {
        try {
          final result = await Process.run(
            'systemctl',
            listing,
            runInShell: false,
          ).timeout(const Duration(seconds: 3));
          if (result.exitCode != 0) continue;
          for (final line in result.stdout.toString().split('\n')) {
            final fields = line.trim().split(RegExp(r'\s+'));
            if (fields.isNotEmpty &&
                matcher.hasMatch(fields.first.toLowerCase())) {
              unitNames.add(fields.first);
            }
          }
        } on Object {
          // No user/system manager in this session: try the other scope.
        }
      }
      for (final unit in unitNames) {
        try {
          final result = await Process.run('systemctl', <String>[
            ...scope,
            'restart',
            unit,
          ], runInShell: false).timeout(const Duration(seconds: 7));
          if (result.exitCode == 0) {
            return _CommandResult(
              true,
              'Перезапущен systemd ${scope.isEmpty ? 'system' : 'user'} unit $unit.',
            );
          }
          final error = result.stderr.toString().trim();
          failures.add(
            '$unit: ${error.isEmpty ? 'exit ${result.exitCode}' : error}',
          );
        } on Object catch (error) {
          failures.add('$unit: $error');
        }
      }
    }
    if (failures.isEmpty) return null;
    return _CommandResult(
      false,
      'Найденные systemd-службы не удалось перезапустить: ${failures.join('; ')}',
    );
  }

  Future<({int pid, String name})?> _findLinuxProcess(
    Set<String> aliases, {
    int? excludingPid,
  }) async {
    String normaliseExecutableName(String value) {
      final basename = value.trim().split('/').last.toLowerCase();
      return basename.endsWith('.exe')
          ? basename.substring(0, basename.length - 4)
          : basename;
    }

    final normalised = aliases.map(normaliseExecutableName).toSet();
    try {
      await for (final entity in Directory('/proc').list(followLinks: false)) {
        final pathSegments = entity.uri.pathSegments
            .where((part) => part.isNotEmpty)
            .toList();
        final pid = pathSegments.isEmpty
            ? null
            : int.tryParse(pathSegments.last);
        if (pid == null || pid == excludingPid || entity is! Directory)
          continue;
        try {
          final name = (await File(
            '${entity.path}/comm',
          ).readAsString()).trim();
          final commandLine = utf8
              .decode(
                await File('${entity.path}/cmdline').readAsBytes(),
                allowMalformed: true,
              )
              .split('\u0000')
              .where((part) => part.isNotEmpty)
              .toList(growable: false);
          final executablePath = await Link('${entity.path}/exe')
              .resolveSymbolicLinks();
          final executableName = normaliseExecutableName(executablePath);
          final argumentNames = commandLine
              .map(normaliseExecutableName)
              .toSet();
          final processNames = <String>{
            normaliseExecutableName(name),
            executableName,
            ...argumentNames,
          };
          // Match an executable identity, not arbitrary command-line text. A
          // proxy name in a CLI flag or path argument must never select and
          // terminate an unrelated desktop application.
          final matched = normalised.any(
            (alias) => processNames.contains(alias),
          );
          if (matched)
            return (pid: pid, name: name.isEmpty ? executableName : name);
        } on Object {
          // Processes may disappear or be hidden by procfs permissions.
        }
      }
    } on Object {
      return null;
    }
    return null;
  }

  Future<_CommandResult?> _restartLinuxProcessByName(
    Set<String> aliases,
  ) async {
    if (!Platform.isLinux) return null;
    final target = await _findLinuxProcess(aliases);
    if (target == null) return null;

    final processDirectory = '/proc/${target.pid}';
    String executable;
    List<String> arguments;
    String workingDirectory;
    try {
      executable = await Link('$processDirectory/exe').resolveSymbolicLinks();
      final commandLine = utf8
          .decode(
            await File('$processDirectory/cmdline').readAsBytes(),
            allowMalformed: true,
          )
          .split('\u0000')
          .where((part) => part.isNotEmpty)
          .toList(growable: false);
      arguments = commandLine.length > 1 ? commandLine.sublist(1) : <String>[];
      try {
        workingDirectory = await Link('$processDirectory/cwd')
            .resolveSymbolicLinks();
      } on Object {
        workingDirectory = Directory.current.path;
      }
    } on Object catch (error) {
      return _CommandResult(
        false,
        'Найден ${target.name} (PID ${target.pid}), но не удалось прочитать его executable/cmdline: $error',
      );
    }

    try {
      Process.killPid(target.pid, ProcessSignal.sigterm);
    } on Object catch (error) {
      return _CommandResult(
        false,
        'Не удалось остановить ${target.name} (PID ${target.pid}): $error',
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 450));
    final respawned = await _findLinuxProcess(
      aliases,
      excludingPid: target.pid,
    );
    if (respawned != null) {
      return _CommandResult(
        true,
        '${target.name} автоматически перезапущен менеджером процессов (PID ${respawned.pid}).',
      );
    }
    if (await Directory(processDirectory).exists()) {
      try {
        Process.killPid(target.pid, ProcessSignal.sigkill);
        await Future<void>.delayed(const Duration(milliseconds: 150));
      } on Object {
        // It may already have exited.
      }
    }
    try {
      final restarted = await Process.start(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        environment: Platform.environment,
        mode: ProcessStartMode.detached,
        runInShell: false,
      );
      return _CommandResult(
        true,
        'Перезапущен процесс ${target.name}: PID ${target.pid} → ${restarted.pid} ($executable).',
      );
    } on Object catch (error) {
      return _CommandResult(
        false,
        '${target.name} был остановлен, но повторный запуск $executable не удался: $error',
      );
    }
  }

  Future<_CommandResult> _executeMacro(String action) async {
    if (HostPlatformBridge.isSupported) {
      return const _CommandResult(
        false,
        'Эти макросы предназначены для desktop-хоста Windows/Linux/macOS.',
      );
    }
    switch (action) {
      case 'show_desktop':
        if (Platform.isLinux) {
          final qdbus = await _runFirstAvailable([
            (
              'qdbus6',
              [
                'org.kde.kglobalaccel',
                '/component/kwin',
                'invokeShortcut',
                'Show Desktop',
              ],
            ),
            (
              'qdbus',
              [
                'org.kde.kglobalaccel',
                '/component/kwin',
                'invokeShortcut',
                'Show Desktop',
              ],
            ),
          ]);
          if (qdbus.ok) return qdbus;
          try {
            return _fromProcess(
              await Process.run('ydotool', const [
                'key',
                '125:1',
                '32:1',
                '32:0',
                '125:0',
              ]),
              'ydotool Win+D',
            );
          } on ProcessException {
            return _CommandResult(
              false,
              'qdbus6 и ydotool недоступны: ${qdbus.message}',
            );
          }
        }
        if (Platform.isWindows) return _sendWindowsCombo([0x5B, 0x44]);
        if (Platform.isMacOS) {
          return _runAppleScript(
            'tell application "System Events" to key code 103',
            label: 'Show Desktop',
          );
        }
        break;
      case 'restart_proxy':
        if (Platform.isLinux) {
          final serviceResult = await _restartLinuxSystemdUnit(
            RegExp(
              r'(sing[-_]box|xray|mihomo|clash|v2ray)',
              caseSensitive: false,
            ),
          );
          if (serviceResult?.ok == true) return serviceResult!;
          final processResult = await _restartLinuxProcessByName(<String>{
            'sing-box',
            'sing_box',
            'xray',
            'mihomo',
            'clash',
            'v2ray',
            'v2rayN',
          });
          if (processResult != null) return processResult;
          return _CommandResult(
            false,
            serviceResult?.message ?? 'Не найден активный proxy unit или процесс: sing-box, v2rayN, xray, mihomo, clash.',
          );
        }
        if (Platform.isWindows) {
          return _runPowerShell(r'''
$p = Get-Process -Name 'v2rayN' -ErrorAction SilentlyContinue | Select-Object -First 1
if ($null -eq $p -or [string]::IsNullOrWhiteSpace($p.Path)) { throw 'Запущенный v2rayN не найден.' }
$exe = $p.Path
Stop-Process -Id $p.Id -Force
Start-Process -FilePath $exe
''');
        }
        if (Platform.isMacOS) {
          final candidates = <(String, List<String>)>[
            ('/opt/homebrew/bin/brew', ['services', 'restart', 'sing-box']),
            ('/usr/local/bin/brew', ['services', 'restart', 'sing-box']),
          ];
          return _runFirstAvailable(candidates);
        }
        break;
      case 'restart_krdp':
        if (Platform.isLinux) {
          final serviceResult = await _restartLinuxSystemdUnit(
            RegExp(
              r'(plasma-krdp[_-]server|app-org\.kde\.krdpserver|krdpserver)',
              caseSensitive: false,
            ),
          );
          if (serviceResult?.ok == true) return serviceResult!;
          final processResult = await _restartLinuxProcessByName(<String>{
            'krdpserver',
          });
          if (processResult != null) return processResult;
          return _CommandResult(
            false,
            serviceResult?.message ?? 'KRDP не найден. Проверены user/system systemd units plasma-krdp_server и app-org.kde.krdpserver, а также процесс krdpserver.',
          );
        }
        if (Platform.isMacOS)
          return const _CommandResult(
            false,
            'KRDP — сервер KDE и на macOS не устанавливается.',
          );
        return const _CommandResult(
          false,
          'Перезапуск KRDP доступен на Linux KDE.',
        );
      case 'monitor_off':
        if (Platform.isLinux) {
          final primary = await _runProcess('qdbus6', const [
            'org.kde.kglobalaccel',
            '/component/org_kde_powerdevil',
            'invokeShortcut',
            'Turn Off Screen',
          ]);
          if (primary.ok) return primary;
          try {
            return _fromProcess(
              await Process.run('kscreen-doctor', const ['--dpms', 'off']),
              'kscreen-doctor',
            );
          } on ProcessException {
            return _CommandResult(
              false,
              'PowerDevil и kscreen-doctor недоступны: ${primary.message}',
            );
          }
        }
        if (Platform.isWindows) {
          try {
            HydraWindowsNativeInput.turnOffMonitor();
            return const _CommandResult(
              true,
              'Команда выключения монитора отправлена через user32.dll.',
            );
          } on Object catch (error) {
            return _CommandResult(false, 'Win32 SendMessage: $error');
          }
        }
        if (Platform.isMacOS)
          return _runProcess('/usr/bin/pmset', const ['displaysleepnow']);
        break;
      case 'lock_screen':
        if (Platform.isLinux)
          return _runProcess('loginctl', const ['lock-session']);
        if (Platform.isWindows)
          return _runProcess('rundll32.exe', const [
            'user32.dll,LockWorkStation',
          ]);
        if (Platform.isMacOS) {
          return _runAppleScript(
            'tell application "System Events" to keystroke "q" using {command down, control down}',
            label: 'Lock screen',
          );
        }
        break;
    }
    return const _CommandResult(false, 'Макрос недоступен на этой платформе.');
  }

  Future<_CommandResult> _runFirstAvailable(
    List<(String, List<String>)> candidates,
  ) async {
    _CommandResult last = const _CommandResult(false, 'Команды не найдены.');
    for (final item in candidates) {
      try {
        final result = await Process.run(item.$1, item.$2, runInShell: false);
        last = _fromProcess(result, item.$1);
        if (last.ok) return last;
      } on ProcessException catch (error) {
        last = _CommandResult(false, error.message);
      }
    }
    return last;
  }

  Future<_CommandResult> _moveMouseAbsolute(int x, int y) async {
    if (Platform.isLinux) {
      try {
        final outcome = await _runBoundedProcess('ydotool', <String>[
          'mousemove',
          '--absolute',
          '$x',
          '$y',
        ], timeout: const Duration(seconds: 1));
        if (outcome.timedOut)
          return const _CommandResult(
            false,
            'ydotool mousemove не завершился за 1 секунду; процесс остановлен.',
          );
        final detail = outcome.stderr.trim();
        return _CommandResult(
          outcome.exitCode == 0,
          outcome.exitCode == 0
              ? 'ydotool абсолютная позиция: $x,$y.'
              : 'ydotool absolute mousemove exit ${outcome.exitCode}: ${detail.isEmpty ? utf8.decode(outcome.stdout, allowMalformed: true) : detail}',
        );
      } on ProcessException catch (error) {
        return _CommandResult(false, 'ydotool недоступен: ${error.message}');
      }
    }
    if (Platform.isWindows) {
      try {
        HydraWindowsNativeInput.moveMouseAbsolute(x, y);
        return const _CommandResult(
          true,
          'Абсолютная позиция курсора установлена через SetCursorPos.',
        );
      } on Object catch (error) {
        return _CommandResult(false, 'Win32 SetCursorPos: $error');
      }
    }
    if (Platform.isMacOS) {
      final script =
          '''
ObjC.import('CoreGraphics');
var result = \$.CGWarpMouseCursorPosition(\$.CGPointMake($x, $y));
if (result !== 0) throw new Error('CGWarpMouseCursorPosition failed: ' + result);
''';
      return _runJxa(script, label: 'CoreGraphics absolute mouse move');
    }
    return const _CommandResult(
      false,
      'Абсолютное управление курсором доступно на Linux/Windows/macOS.',
    );
  }

  Future<_CommandResult> _moveMouse(int dx, int dy) async {
    if (Platform.isLinux) {
      try {
        return _fromProcess(
          await Process.run('ydotool', ['mousemove', '-x', '$dx', '-y', '$dy']),
          'ydotool mousemove',
        );
      } on ProcessException catch (error) {
        return _CommandResult(false, 'ydotool недоступен: ${error.message}');
      }
    }
    if (Platform.isWindows) {
      try {
        HydraWindowsNativeInput.moveMouse(dx, dy);
        return const _CommandResult(
          true,
          'Относительное движение отправлено через user32.dll.',
        );
      } on Object catch (error) {
        return _CommandResult(false, 'Win32 mouse_event: $error');
      }
    }
    if (Platform.isMacOS) {
      final x = dx >= 0 ? '+$dx' : '$dx';
      final y = dy >= 0 ? '+$dy' : '$dy';
      final cliclickResult = await _tryCliclick(['m:$x,$y']);
      if (cliclickResult != null) return cliclickResult;
      final script =
          '''
ObjC.import('CoreGraphics');
var currentEvent = \$.CGEventCreate(null);
var point = \$.CGEventGetLocation(currentEvent);
var target = \$.CGPointMake(point.x + $dx, point.y + $dy);
var event = \$.CGEventCreateMouseEvent(null, \$.kCGEventMouseMoved, target, \$.kCGMouseButtonLeft);
if (event.isNil()) throw new Error('CGEventCreateMouseEvent failed');
\$.CGEventPost(\$.kCGHIDEventTap, event);
''';
      return _runJxa(script, label: 'CoreGraphics mouse move');
    }
    return const _CommandResult(
      false,
      'Относительное движение мыши доступно на Windows/Linux/macOS.',
    );
  }

  Future<_CommandResult> _clickMouse(String button) async {
    if (Platform.isLinux) {
      final code = switch (button) {
        'left' => '0xC0',
        'right' => '0xC1',
        'middle' => '0xC2',
        _ => '',
      };
      if (code.isEmpty)
        return const _CommandResult(false, 'Неизвестная кнопка мыши.');
      try {
        return _fromProcess(
          await Process.run('ydotool', ['click', code]),
          'ydotool click',
        );
      } on ProcessException catch (error) {
        return _CommandResult(false, 'ydotool недоступен: ${error.message}');
      }
    }
    if (Platform.isWindows) {
      try {
        HydraWindowsNativeInput.clickMouse(button);
        return const _CommandResult(true, 'Щелчок отправлен через user32.dll.');
      } on Object catch (error) {
        return _CommandResult(false, 'Win32 mouse_event: $error');
      }
    }
    if (Platform.isMacOS) {
      final command = switch (button) {
        'left' => 'c:.',
        'right' => 'rc:.',
        'middle' => 'mc:.',
        _ => '',
      };
      if (command.isEmpty)
        return const _CommandResult(false, 'Неизвестная кнопка мыши.');
      if (button != 'middle') {
        final cliclickResult = await _tryCliclick([command]);
        if (cliclickResult != null) return cliclickResult;
      }
      final eventNames = switch (button) {
        'left' => (
          'kCGEventLeftMouseDown',
          'kCGEventLeftMouseUp',
          'kCGMouseButtonLeft',
        ),
        'right' => (
          'kCGEventRightMouseDown',
          'kCGEventRightMouseUp',
          'kCGMouseButtonRight',
        ),
        'middle' => (
          'kCGEventOtherMouseDown',
          'kCGEventOtherMouseUp',
          'kCGMouseButtonCenter',
        ),
        _ => null,
      };
      if (eventNames == null)
        return const _CommandResult(false, 'Неизвестная кнопка мыши.');
      final script =
          '''
ObjC.import('CoreGraphics');
var currentEvent = \$.CGEventCreate(null);
var point = \$.CGEventGetLocation(currentEvent);
var down = \$.CGEventCreateMouseEvent(null, \$.${eventNames.$1}, point, \$.${eventNames.$3});
var up = \$.CGEventCreateMouseEvent(null, \$.${eventNames.$2}, point, \$.${eventNames.$3});
if (down.isNil() || up.isNil()) throw new Error('CGEventCreateMouseEvent failed');
\$.CGEventPost(\$.kCGHIDEventTap, down);
\$.CGEventPost(\$.kCGHIDEventTap, up);
''';
      return _runJxa(script, label: 'CoreGraphics mouse click');
    }
    return const _CommandResult(
      false,
      'Клики мыши на этой платформе не поддерживаются.',
    );
  }

  Future<_CommandResult> _scrollMouse(int deltaY) async {
    if (Platform.isLinux) {
      try {
        return _fromProcess(
          await Process.run('ydotool', [
            'mousemove',
            '--wheel',
            '-x',
            '0',
            '-y',
            '$deltaY',
          ]),
          'ydotool mousemove --wheel',
        );
      } on ProcessException catch (error) {
        return _CommandResult(
          false,
          'ydotool wheel недоступен: ${error.message}',
        );
      }
    }
    if (Platform.isWindows) {
      try {
        HydraWindowsNativeInput.scrollMouse(deltaY < 0 ? 120 : -120);
        return const _CommandResult(
          true,
          'Прокрутка отправлена через user32.dll.',
        );
      } on Object catch (error) {
        return _CommandResult(false, 'Win32 mouse_event: $error');
      }
    }
    if (Platform.isMacOS) {
      final lines = (deltaY / 40).round().clamp(-40, 40);
      if (lines == 0) return const _CommandResult(true, 'Нулевая прокрутка.');
      final script =
          '''
ObjC.import('CoreGraphics');
var event = \$.CGEventCreateScrollWheelEvent(null, \$.kCGScrollEventUnitLine, 1, $lines);
if (event.isNil()) throw new Error('CGEventCreateScrollWheelEvent failed');
\$.CGEventPost(\$.kCGHIDEventTap, event);
''';
      return _runJxa(script, label: 'CoreGraphics scroll');
    }
    return const _CommandResult(
      false,
      'Прокрутка недоступна на этой платформе.',
    );
  }

  Future<_CommandResult> _sendWindowsCombo(List<int> keys) async {
    try {
      HydraWindowsNativeInput.keyCombo(keys);
      return const _CommandResult(
        true,
        'Комбинация клавиш отправлена через user32.dll.',
      );
    } on Object catch (error) {
      return _CommandResult(false, 'Win32 keybd_event: $error');
    }
  }

  Future<_CommandResult?> _tryCliclick(List<String> arguments) async {
    final candidates = <String>[
      '/opt/homebrew/bin/cliclick',
      '/usr/local/bin/cliclick',
      'cliclick',
    ];
    for (final executable in candidates) {
      try {
        final result = await Process.run(
          executable,
          arguments,
          runInShell: false,
          stdoutEncoding: utf8,
          stderrEncoding: utf8,
        ).timeout(const Duration(seconds: 4));
        if (result.exitCode == 0) return _fromProcess(result, 'cliclick');
      } on ProcessException {
        // Try the next Homebrew prefix or the PATH entry.
      } on TimeoutException {
        return const _CommandResult(
          false,
          'cliclick не завершился за 4 секунды.',
        );
      }
    }
    return null;
  }

  Future<_CommandResult> _runAppleScript(
    String script, {
    String label = 'osascript',
  }) async {
    try {
      final result = await Process.run(
        '/usr/bin/osascript',
        ['-e', script],
        runInShell: false,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(const Duration(seconds: 8));
      final converted = _fromProcess(result, label);
      if (!converted.ok &&
          converted.message.toLowerCase().contains('not authorized')) {
        return _CommandResult(
          false,
          '${converted.message} Разреши BLACK HYDRA управлять System Events в System Settings → Privacy & Security → Automation.',
        );
      }
      return converted;
    } on ProcessException catch (error) {
      return _CommandResult(
        false,
        'Не удалось запустить osascript: ${error.message}',
      );
    } on TimeoutException {
      return _CommandResult(false, 'osascript не завершился за 8 секунд.');
    }
  }

  Future<_CommandResult> _runJxa(
    String script, {
    String label = 'JavaScript for Automation',
  }) async {
    try {
      final result = await Process.run(
        '/usr/bin/osascript',
        ['-l', 'JavaScript', '-e', script],
        runInShell: false,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(const Duration(seconds: 8));
      final converted = _fromProcess(result, label);
      final lowerMessage = converted.message.toLowerCase();
      if (!converted.ok &&
          (lowerMessage.contains('not authorized') ||
              lowerMessage.contains('not permitted'))) {
        return _CommandResult(
          false,
          '${converted.message} Разреши BLACK HYDRA доступ в System Settings → Privacy & Security → Accessibility и Automation.',
        );
      }
      return converted;
    } on ProcessException catch (error) {
      return _CommandResult(
        false,
        'Не удалось запустить osascript JXA: ${error.message}',
      );
    } on TimeoutException {
      return _CommandResult(false, 'JXA не завершился за 8 секунд.');
    }
  }

  String _appleScriptTextExpression(String text) {
    if (text.isEmpty) return '""';
    final parts = <String>[];
    final buffer = StringBuffer();
    void flush() {
      if (buffer.length == 0) return;
      final escaped = buffer
          .toString()
          .replaceAll('\\', '\\\\')
          .replaceAll('"', '\\"');
      parts.add('"$escaped"');
      buffer.clear();
    }

    final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    for (final rune in normalized.runes) {
      if (rune == 10) {
        flush();
        parts.add('return');
      } else if (rune == 9) {
        flush();
        parts.add('tab');
      } else {
        buffer.writeCharCode(rune);
      }
    }
    flush();
    return parts.join(' & ');
  }

  int? _macVirtualKey(String key) {
    const special = <String, int>{
      'Esc': 53,
      'Escape': 53,
      'Tab': 48,
      'Enter': 36,
      'Return': 36,
      'Backspace': 51,
      '⌫': 51,
      'Delete': 117,
      'Del': 117,
      'Insert': 114,
      'Ins': 114,
      'Home': 115,
      'End': 119,
      'PageUp': 116,
      'PgUp': 116,
      'PageDown': 121,
      'PgDn': 121,
      'ArrowUp': 126,
      '↑': 126,
      'ArrowDown': 125,
      '↓': 125,
      'ArrowLeft': 123,
      '←': 123,
      'ArrowRight': 124,
      '→': 124,
      'Ctrl': 59,
      'Control': 59,
      'Alt': 58,
      'Option': 58,
      'Shift': 56,
      'Meta': 55,
      'Win': 55,
      'Command': 55,
      'Space': 49,
      ' ': 49,
      'CapsLock': 57,
      'PrintScreen': 105,
      'PrtSc': 105,
      'F1': 122,
      'F2': 120,
      'F3': 99,
      'F4': 118,
      'F5': 96,
      'F6': 97,
      'F7': 98,
      'F8': 100,
      'F9': 101,
      'F10': 109,
      'F11': 103,
      'F12': 111,
      '-': 27,
      '=': 24,
      '[': 33,
      ']': 30,
      ';': 41,
      "'": 39,
      ',': 43,
      '.': 47,
      '/': 44,
      '\\': 42,
      '`': 50,
      'Numpad0': 82,
      'Numpad1': 83,
      'Numpad2': 84,
      'Numpad3': 85,
      'Numpad4': 86,
      'Numpad5': 87,
      'Numpad6': 88,
      'Numpad7': 89,
      'Numpad8': 91,
      'Numpad9': 92,
      'NumpadDivide': 75,
      'NumpadMultiply': 67,
      'NumpadSubtract': 78,
      'NumpadAdd': 69,
      'NumpadDecimal': 65,
      'NumpadEnter': 76,
    };
    if (special.containsKey(key)) return special[key];
    final upper = key.toUpperCase();
    const letters = <String, int>{
      'A': 0,
      'S': 1,
      'D': 2,
      'F': 3,
      'H': 4,
      'G': 5,
      'Z': 6,
      'X': 7,
      'C': 8,
      'V': 9,
      'B': 11,
      'Q': 12,
      'W': 13,
      'E': 14,
      'R': 15,
      'Y': 16,
      'T': 17,
      'O': 31,
      'U': 32,
      'I': 34,
      'P': 35,
      'L': 37,
      'J': 38,
      'K': 40,
      'M': 46,
      'N': 45,
    };
    if (letters.containsKey(upper)) return letters[upper];
    const digits = <String, int>{
      '1': 18,
      '2': 19,
      '3': 20,
      '4': 21,
      '5': 23,
      '6': 22,
      '7': 26,
      '8': 28,
      '9': 25,
      '0': 29,
    };
    return digits[key];
  }

  Future<_CommandResult> _runPowerShell(
    String script, {
    Map<String, Object>? prefixVariables,
  }) async {
    final declarations = (prefixVariables ?? const <String, Object>{}).entries
        .map((entry) => r'$' + entry.key + ' = ' + entry.value.toString())
        .join('\n');
    final fullScript =
        '\$ErrorActionPreference = \"Stop\"\n$declarations\n$script';
    final encoded = base64Encode(_utf16Le(fullScript));
    try {
      final result = await Process.run(
        'powershell.exe',
        [
          '-NoProfile',
          '-NonInteractive',
          '-STA',
          '-ExecutionPolicy',
          'Bypass',
          '-EncodedCommand',
          encoded,
        ],
        runInShell: false,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      return _fromProcess(result, 'PowerShell');
    } on ProcessException catch (error) {
      return _CommandResult(false, 'PowerShell недоступен: ${error.message}');
    }
  }

  List<int> _utf16Le(String text) => text.codeUnits
      .expand((unit) => [unit & 0xff, (unit >> 8) & 0xff])
      .toList(growable: false);

  Future<_CommandResult> _runProcess(
    String executable,
    List<String> args,
  ) async {
    try {
      return _fromProcess(
        await Process.run(executable, args, runInShell: false),
        executable,
      );
    } on ProcessException catch (error) {
      return _CommandResult(false, '$executable: ${error.message}');
    }
  }

  _CommandResult _fromProcess(
    ProcessResult result,
    String label, {
    String? value,
  }) {
    final ok = result.exitCode == 0;
    final out = result.stdout?.toString().trim() ?? '';
    final err = result.stderr?.toString().trim() ?? '';
    return _CommandResult(
      ok,
      ok
          ? (out.isEmpty ? '$label выполнена.' : out)
          : '$label exit ${result.exitCode}: ${err.isEmpty ? out : err}',
      value: value ?? out,
    );
  }

  int? _linuxKeyCode(String key) {
    const special = <String, int>{
      'Esc': 1,
      'Escape': 1,
      'Tab': 15,
      'Enter': 28,
      'Backspace': 14,
      '⌫': 14,
      'Delete': 111,
      'Del': 111,
      'Insert': 110,
      'Ins': 110,
      'Home': 102,
      'End': 107,
      'PageUp': 104,
      'PgUp': 104,
      'PageDown': 109,
      'PgDn': 109,
      'ArrowUp': 103,
      '↑': 103,
      'ArrowDown': 108,
      '↓': 108,
      'ArrowLeft': 105,
      '←': 105,
      'ArrowRight': 106,
      '→': 106,
      'Ctrl': 29,
      'Control': 29,
      'Alt': 56,
      'Shift': 42,
      'Meta': 125,
      'Win': 125,
      'Space': 57,
      ' ': 57,
      'CapsLock': 58,
      'NumLock': 69,
      'Menu': 127,
      'PrintScreen': 99,
      'PrtSc': 99,
      'Numpad0': 82,
      'Numpad1': 79,
      'Numpad2': 80,
      'Numpad3': 81,
      'Numpad4': 75,
      'Numpad5': 76,
      'Numpad6': 77,
      'Numpad7': 71,
      'Numpad8': 72,
      'Numpad9': 73,
      'NumpadDivide': 98,
      'NumpadMultiply': 55,
      'NumpadSubtract': 74,
      'NumpadAdd': 78,
      'NumpadDecimal': 83,
      'NumpadEnter': 96,
      'F1': 59,
      'F2': 60,
      'F3': 61,
      'F4': 62,
      'F5': 63,
      'F6': 64,
      'F7': 65,
      'F8': 66,
      'F9': 67,
      'F10': 68,
      'F11': 87,
      'F12': 88,
      '-': 12,
      '=': 13,
      '[': 26,
      ']': 27,
      ';': 39,
      "'": 40,
      ',': 51,
      '.': 52,
      '/': 53,
      r'\': 43,
      '`': 41,
      '*': 55,
      '+': 78,
      '−': 74,
    };
    if (special.containsKey(key)) return special[key];
    final upper = key.toUpperCase();
    const letters = <String, int>{
      'A': 30,
      'B': 48,
      'C': 46,
      'D': 32,
      'E': 18,
      'F': 33,
      'G': 34,
      'H': 35,
      'I': 23,
      'J': 36,
      'K': 37,
      'L': 38,
      'M': 50,
      'N': 49,
      'O': 24,
      'P': 25,
      'Q': 16,
      'R': 19,
      'S': 31,
      'T': 20,
      'U': 22,
      'V': 47,
      'W': 17,
      'X': 45,
      'Y': 21,
      'Z': 44,
    };
    if (letters.containsKey(upper)) return letters[upper];
    if (key.length == 1 && RegExp(r'^[0-9]$').hasMatch(key))
      return int.parse(key) == 0 ? 11 : int.parse(key) + 1;
    return null;
  }

  int? _windowsVirtualKey(String key) {
    const special = <String, int>{
      'Esc': 0x1B,
      'Escape': 0x1B,
      'Tab': 0x09,
      'Enter': 0x0D,
      'Backspace': 0x08,
      '⌫': 0x08,
      'Delete': 0x2E,
      'Del': 0x2E,
      'Insert': 0x2D,
      'Ins': 0x2D,
      'Home': 0x24,
      'End': 0x23,
      'PageUp': 0x21,
      'PgUp': 0x21,
      'PageDown': 0x22,
      'PgDn': 0x22,
      'ArrowUp': 0x26,
      '↑': 0x26,
      'ArrowDown': 0x28,
      '↓': 0x28,
      'ArrowLeft': 0x25,
      '←': 0x25,
      'ArrowRight': 0x27,
      '→': 0x27,
      'Ctrl': 0x11,
      'Control': 0x11,
      'Alt': 0x12,
      'Shift': 0x10,
      'Meta': 0x5B,
      'Win': 0x5B,
      'Space': 0x20,
      ' ': 0x20,
      'CapsLock': 0x14,
      'NumLock': 0x90,
      'Menu': 0x5D,
      'PrintScreen': 0x2C,
      'PrtSc': 0x2C,
      'Numpad0': 0x60,
      'Numpad1': 0x61,
      'Numpad2': 0x62,
      'Numpad3': 0x63,
      'Numpad4': 0x64,
      'Numpad5': 0x65,
      'Numpad6': 0x66,
      'Numpad7': 0x67,
      'Numpad8': 0x68,
      'Numpad9': 0x69,
      'NumpadDivide': 0x6F,
      'NumpadMultiply': 0x6A,
      'NumpadSubtract': 0x6D,
      'NumpadAdd': 0x6B,
      'NumpadDecimal': 0x6E,
      'NumpadEnter': 0x0D,
      'F1': 0x70,
      'F2': 0x71,
      'F3': 0x72,
      'F4': 0x73,
      'F5': 0x74,
      'F6': 0x75,
      'F7': 0x76,
      'F8': 0x77,
      'F9': 0x78,
      'F10': 0x79,
      'F11': 0x7A,
      'F12': 0x7B,
      '-': 0xBD,
      '=': 0xBB,
      '[': 0xDB,
      ']': 0xDD,
      ';': 0xBA,
      "'": 0xDE,
      ',': 0xBC,
      '.': 0xBE,
      '/': 0xBF,
      r'\': 0xDC,
      '`': 0xC0,
      '*': 0x6A,
      '+': 0x6B,
      '−': 0x6D,
    };
    if (special.containsKey(key)) return special[key];
    if (key.length == 1) {
      final code = key.toUpperCase().codeUnitAt(0);
      if ((code >= 48 && code <= 57) || (code >= 65 && code <= 90)) return code;
    }
    return null;
  }

  Future<Directory> _resolveDropDirectory() async {
    if (_providedDropDirectory != null) return _providedDropDirectory;
    if (Platform.isAndroid || Platform.isIOS) {
      final path = await HostPlatformBridge.downloadsDirectory();
      return Directory(path);
    }
    final home = Platform.isWindows
        ? (Platform.environment['USERPROFILE'] ??
              Platform.environment['HOME'] ??
              Directory.current.path)
        : (Platform.environment['HOME'] ?? Directory.current.path);
    return Directory(
      '$home${Platform.pathSeparator}Downloads${Platform.pathSeparator}BlackHydra_Drop',
    );
  }

  String _safeFileName(String raw, {bool decode = true}) {
    final decoded = (decode ? Uri.decodeComponent(raw) : raw).trim();
    final windowsBaseName = decoded.split('.').first.toUpperCase();
    final windowsReserved =
        Platform.isWindows &&
        (decoded.endsWith('.') ||
            decoded.endsWith(' ') ||
            const <String>{
              'CON',
              'PRN',
              'AUX',
              'NUL',
            }.contains(windowsBaseName) ||
            RegExp(
              r'^(COM|LPT)[1-9]$',
              caseSensitive: false,
            ).hasMatch(windowsBaseName));
    if (decoded.isEmpty ||
        decoded == '.' ||
        decoded == '..' ||
        decoded.startsWith('.') ||
        decoded.endsWith('.part') ||
        decoded.contains('/') ||
        decoded.contains('\\') ||
        decoded.contains(':') ||
        decoded.contains(RegExp(r'[\x00-\x1F<>|?*"]')) ||
        decoded.length > 180 ||
        windowsReserved) {
      throw const FormatException(
        'Недопустимое имя файла. Используй простое имя без пути и служебных расширений.',
      );
    }
    return decoded;
  }

  Future<void> _jsonResponse(
    HttpRequest request,
    int status,
    Map<String, Object?> data,
  ) async {
    request.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
      ..headers.set('X-Content-Type-Options', 'nosniff')
      ..write(jsonEncode(data));
    await request.response.close();
  }

  File _partialUploadFile(Directory directory, String name) =>
      File('${directory.path}${Platform.pathSeparator}$name.part');

  File _uploadMetadataFile(Directory directory, String name) => File(
    '${directory.path}${Platform.pathSeparator}.$name.hydra-upload.json',
  );

  File _completedUploadMetadataFile(Directory directory, String name) => File(
    '${directory.path}${Platform.pathSeparator}.$name.hydra-complete.json',
  );

  Future<Map<String, Object?>?> _readUploadMetadata(File file) async {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file) {
      return null;
    }
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return null;
      return Map<String, Object?>.from(decoded);
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  Future<void> _writeUploadMetadata(
    File file,
    Map<String, Object?> metadata,
  ) async {
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(jsonEncode(metadata), flush: true);
    if (await file.exists()) await file.delete();
    await temporary.rename(file.path);
  }

  String _requiredUploadId(String? raw) {
    final value = (raw ?? '').trim();
    if (value.length < 24 ||
        value.length > 128 ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(value)) {
      throw const FormatException('Missing or invalid uploadId.');
    }
    return value;
  }

  int _parseNonNegativeInt(String? raw, String field, {int? maximum}) {
    final value = int.tryParse(raw ?? '');
    if (value == null || value < 0 || (maximum != null && value > maximum)) {
      throw FormatException('Invalid $field.');
    }
    return value;
  }

  Future<void> _handleListFiles(HttpRequest request) async {
    try {
      final directory = _resolvedDropDirectory ?? await _resolveDropDirectory();
      await directory.create(recursive: true);
      final items = <Map<String, Object?>>[];
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.isEmpty
            ? ''
            : entity.uri.pathSegments.last;
        if (name.isEmpty ||
            name.startsWith('.') ||
            name.endsWith('.part') ||
            name.endsWith('.tmp'))
          continue;
        final type = await FileSystemEntity.type(
          entity.path,
          followLinks: false,
        );
        if (type != FileSystemEntityType.file) continue;
        final stat = await entity.stat();
        items.add({
          'name': name,
          'size': stat.size,
          'modified': stat.modified.toUtc().toIso8601String(),
        });
      }
      items.sort(
        (a, b) => (b['modified'] as String).compareTo(a['modified'] as String),
      );
      await _jsonResponse(request, HttpStatus.ok, {
        'ok': true,
        'files': items,
        'directory': directory.path,
      });
    } on Object catch (error) {
      try {
        await _jsonResponse(request, HttpStatus.internalServerError, {
          'ok': false,
          'error': error.toString(),
        });
      } catch (_) {
        try {
          await request.response.close();
        } catch (_) {}
      }
    }
  }

  /// Returns durable upload progress. A completed receipt lets a client detect
  /// a lost final HTTP response without uploading the file a second time.
  Future<void> _handleUploadStatus(HttpRequest request) async {
    try {
      final rawName = request.uri.queryParameters['name'];
      if (rawName == null) throw const FormatException('Missing name.');
      final name = _safeFileName(rawName, decode: false);
      final uploadId = request.uri.queryParameters['uploadId'];
      final totalRaw = request.uri.queryParameters['total'];
      final total = totalRaw == null
          ? null
          : _parseNonNegativeInt(totalRaw, 'total');
      final directory = _resolvedDropDirectory ?? await _resolveDropDirectory();
      await directory.create(recursive: true);
      final part = _partialUploadFile(directory, name);
      final target = File('${directory.path}${Platform.pathSeparator}$name');
      final metadataFile = _uploadMetadataFile(directory, name);
      final completedFile = _completedUploadMetadataFile(directory, name);

      final completed = await _readUploadMetadata(completedFile);
      if (completed != null) {
        final completedId = completed['uploadId']?.toString();
        final completedTotal = (completed['total'] as num?)?.toInt();
        if ((uploadId == null || uploadId == completedId) &&
            (total == null || total == completedTotal) &&
            await FileSystemEntity.type(target.path, followLinks: false) ==
                FileSystemEntityType.file) {
          final stat = await target.stat();
          if (completedTotal == stat.size) {
            await _jsonResponse(request, HttpStatus.ok, {
              'ok': true,
              'name': name,
              'uploadedBytes': stat.size,
              'totalBytes': stat.size,
              'complete': true,
            });
            return;
          }
        }
      }

      final metadata = await _readUploadMetadata(metadataFile);
      if (metadata != null) {
        if (uploadId != null && metadata['uploadId'] != uploadId) {
          await _jsonResponse(request, HttpStatus.conflict, {
            'ok': false,
            'error': 'upload_id_mismatch',
          });
          return;
        }
        if (total != null && metadata['total'] != total) {
          await _jsonResponse(request, HttpStatus.conflict, {
            'ok': false,
            'error': 'total_mismatch',
          });
          return;
        }
      }

      // Recover the narrow crash window after .part was atomically renamed but
      // before its completion receipt could be written.
      if (metadata != null &&
          await FileSystemEntity.type(target.path, followLinks: false) ==
              FileSystemEntityType.file) {
        final targetSize = await target.length();
        final metadataTotal = (metadata['total'] as num?)?.toInt();
        if (metadataTotal == targetSize) {
          await _writeUploadMetadata(completedFile, metadata);
          if (await metadataFile.exists()) await metadataFile.delete();
          await _jsonResponse(request, HttpStatus.ok, {
            'ok': true,
            'name': name,
            'uploadedBytes': targetSize,
            'totalBytes': targetSize,
            'complete': true,
          });
          return;
        }
      }
      if (await FileSystemEntity.type(target.path, followLinks: false) ==
          FileSystemEntityType.file) {
        await _jsonResponse(request, HttpStatus.conflict, {
          'ok': false,
          'error': 'destination_exists',
        });
        return;
      }
      final partType = await FileSystemEntity.type(
        part.path,
        followLinks: false,
      );
      if (partType != FileSystemEntityType.notFound &&
          partType != FileSystemEntityType.file) {
        await _jsonResponse(request, HttpStatus.conflict, {
          'ok': false,
          'error': 'partial_path_is_not_a_regular_file',
        });
        return;
      }
      final uploaded = partType == FileSystemEntityType.file
          ? await part.length()
          : 0;
      final declaredTotal = (metadata?['total'] as num?)?.toInt() ?? total;
      if (declaredTotal != null && uploaded > declaredTotal) {
        await _jsonResponse(request, HttpStatus.conflict, {
          'ok': false,
          'error': 'partial_exceeds_total',
          'uploadedBytes': uploaded,
        });
        return;
      }
      await _jsonResponse(request, HttpStatus.ok, {
        'ok': true,
        'name': name,
        'uploadedBytes': uploaded,
        if (declaredTotal != null) 'totalBytes': declaredTotal,
        'complete': false,
      });
    } on FormatException catch (error) {
      await _jsonResponse(request, HttpStatus.badRequest, {
        'ok': false,
        'error': error.message,
      });
    } on Object catch (error) {
      try {
        await _jsonResponse(request, HttpStatus.internalServerError, {
          'ok': false,
          'error': error.toString(),
        });
      } catch (_) {
        try {
          await request.response.close();
        } catch (_) {}
      }
    }
  }

  /// Resumable upload protocol. Each request carries one finite chunk; the
  /// body is never collected in memory. Data is persisted in 64 KiB writes.
  /// If the peer disconnects, the .part and metadata are intentionally kept.
  Future<void> _handleUpload(HttpRequest request) async {
    String? reservedName;
    String? reservedLockName;
    RandomAccessFile? handle;
    var bytesWritten = 0;
    try {
      request.response.persistentConnection = true;
      final rawName = request.uri.queryParameters['name'];
      if (rawName == null) throw const FormatException('Missing name.');
      final name = _safeFileName(rawName, decode: false);
      final uploadId = _requiredUploadId(
        request.uri.queryParameters['uploadId'],
      );
      final offset = _parseNonNegativeInt(
        request.uri.queryParameters['offset'],
        'offset',
      );
      final total = _parseNonNegativeInt(
        request.uri.queryParameters['total'],
        'total',
      );
      if (offset > total) throw const FormatException('offset exceeds total.');
      if (request.contentLength > 0 && request.contentLength > total - offset) {
        throw const FormatException(
          'Chunk length exceeds remaining file length.',
        );
      }
      final lockName = Platform.isWindows ? name.toLowerCase() : name;
      if (!_uploadsInProgress.add(lockName)) {
        await _jsonResponse(request, HttpStatus.conflict, {
          'ok': false,
          'error': 'upload_in_progress',
        });
        return;
      }
      reservedName = name;
      reservedLockName = lockName;

      final directory = _resolvedDropDirectory ?? await _resolveDropDirectory();
      await directory.create(recursive: true);
      final part = _partialUploadFile(directory, name);
      final target = File('${directory.path}${Platform.pathSeparator}$name');
      final metadataFile = _uploadMetadataFile(directory, name);
      final completedFile = _completedUploadMetadataFile(directory, name);

      final completed = await _readUploadMetadata(completedFile);
      if (completed != null &&
          completed['uploadId'] == uploadId &&
          completed['total'] == total &&
          await FileSystemEntity.type(target.path, followLinks: false) ==
              FileSystemEntityType.file) {
        final stat = await target.stat();
        if (stat.size == total) {
          await _jsonResponse(request, HttpStatus.created, {
            'ok': true,
            'name': name,
            'uploadedBytes': total,
            'totalBytes': total,
            'complete': true,
            'alreadyCompleted': true,
          });
          return;
        }
      }
      final metadata = await _readUploadMetadata(metadataFile);
      if (metadata != null &&
          metadata['uploadId'] == uploadId &&
          metadata['total'] == total &&
          await FileSystemEntity.type(target.path, followLinks: false) ==
              FileSystemEntityType.file) {
        final targetSize = await target.length();
        if (targetSize == total) {
          await _writeUploadMetadata(completedFile, metadata);
          if (await metadataFile.exists()) await metadataFile.delete();
          await _jsonResponse(request, HttpStatus.created, {
            'ok': true,
            'name': name,
            'uploadedBytes': total,
            'totalBytes': total,
            'complete': true,
            'recoveredCommit': true,
          });
          return;
        }
      }
      if (await FileSystemEntity.type(target.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        await _jsonResponse(request, HttpStatus.conflict, {
          'ok': false,
          'error': 'destination_exists',
        });
        return;
      }

      final partType = await FileSystemEntity.type(
        part.path,
        followLinks: false,
      );
      if (partType != FileSystemEntityType.notFound &&
          partType != FileSystemEntityType.file) {
        await _jsonResponse(request, HttpStatus.conflict, {
          'ok': false,
          'error': 'partial_path_is_not_a_regular_file',
        });
        return;
      }
      if (metadata == null) {
        if (offset != 0 || partType == FileSystemEntityType.file) {
          await _jsonResponse(request, HttpStatus.conflict, {
            'ok': false,
            'error': 'resume_metadata_missing',
            'uploadedBytes': partType == FileSystemEntityType.file
                ? await part.length()
                : 0,
          });
          return;
        }
        await _writeUploadMetadata(metadataFile, {
          'uploadId': uploadId,
          'total': total,
          'createdAt': DateTime.now().toUtc().toIso8601String(),
        });
      } else if (metadata['uploadId'] != uploadId ||
          metadata['total'] != total) {
        await _jsonResponse(request, HttpStatus.conflict, {
          'ok': false,
          'error': 'upload_identity_mismatch',
        });
        return;
      }

      if (partType == FileSystemEntityType.notFound) {
        await part.create(exclusive: true);
      }
      final currentLength = await part.length();
      if (currentLength != offset) {
        await _jsonResponse(request, HttpStatus.conflict, {
          'ok': false,
          'error': 'offset_mismatch',
          'uploadedBytes': currentLength,
          'totalBytes': total,
        });
        return;
      }
      if (request.contentLength == 0 && offset != total) {
        await _jsonResponse(request, HttpStatus.badRequest, {
          'ok': false,
          'error': 'empty_chunk_before_end',
        });
        return;
      }

      // FileMode.append is intentional: offset is checked against the actual
      // on-disk length first. setPosition documents and enforces the resume point.
      handle = await part.open(mode: FileMode.append);
      await handle.setPosition(offset);
      var sinceFlush = 0;
      var requestBytes = 0;
      try {
        await for (final incoming in request) {
          var cursor = 0;
          while (cursor < incoming.length) {
            final remaining = total - offset - bytesWritten;
            if (remaining <= 0)
              throw const FormatException(
                'Upload body exceeds declared total.',
              );
            final count = min(
              64 * 1024,
              min(incoming.length - cursor, remaining),
            );
            await handle.writeFrom(incoming, cursor, cursor + count);
            cursor += count;
            bytesWritten += count;
            requestBytes += count;
            sinceFlush += count;
            if (sinceFlush >= 4 * 1024 * 1024) {
              await handle.flush();
              sinceFlush = 0;
            }
          }
        }
        await handle.flush();
      } on Object {
        // Flush the exact bytes that reached the file and leave .part intact.
        try {
          await handle.flush();
        } on Object {}
        rethrow;
      } finally {
        await handle.close();
        handle = null;
      }

      if (request.contentLength >= 0 && requestBytes != request.contentLength) {
        final durableLength = await part.length();
        await _jsonResponse(request, HttpStatus.ok, {
          'ok': true,
          'complete': false,
          'uploadedBytes': durableLength,
          'totalBytes': total,
          'shortChunk': true,
        });
        return;
      }

      final uploaded = await part.length();
      if (uploaded > total || uploaded != offset + bytesWritten) {
        await _jsonResponse(request, HttpStatus.conflict, {
          'ok': false,
          'error': 'partial_length_mismatch',
          'uploadedBytes': uploaded,
          'totalBytes': total,
        });
        return;
      }
      if (uploaded == total) {
        if (await FileSystemEntity.type(target.path, followLinks: false) !=
            FileSystemEntityType.notFound) {
          await _jsonResponse(request, HttpStatus.conflict, {
            'ok': false,
            'error': 'destination_exists',
          });
          return;
        }
        // Same-directory rename is atomic. Keep an upload receipt so a client
        // that lost the final response can discover successful completion.
        await part.rename(target.path);
        await _writeUploadMetadata(completedFile, {
          'uploadId': uploadId,
          'total': total,
          'completedAt': DateTime.now().toUtc().toIso8601String(),
        });
        if (await metadataFile.exists()) await metadataFile.delete();
        _addLog('Получен файл $name ($total байт).', level: 'success');
        await _jsonResponse(request, HttpStatus.created, {
          'ok': true,
          'name': name,
          'uploadedBytes': total,
          'totalBytes': total,
          'complete': true,
        });
      } else {
        await _jsonResponse(request, HttpStatus.ok, {
          'ok': true,
          'name': name,
          'uploadedBytes': uploaded,
          'totalBytes': total,
          'complete': false,
        });
      }
    } on FormatException catch (error) {
      if (handle != null) {
        try {
          await handle.flush();
          await handle.close();
        } on Object {}
        handle = null;
      }
      try {
        await _jsonResponse(request, HttpStatus.badRequest, {
          'ok': false,
          'error': error.message,
          'bytesWritten': bytesWritten,
        });
      } catch (_) {
        try {
          await request.response.close();
        } catch (_) {}
      }
    } on SocketException {
      if (handle != null) {
        try {
          await handle.flush();
          await handle.close();
        } on Object {}
        handle = null;
      }
      _addLog(
        'Соединение оборвалось при загрузке ${reservedName ?? 'файла'}; .part сохранён ($bytesWritten байт в этом запросе).',
        level: 'warning',
      );
      try {
        try {
          await _jsonResponse(request, HttpStatus.ok, {
            'ok': false,
            'error': 'connection_interrupted',
            'bytesWritten': bytesWritten,
          });
        } on Object {}
      } catch (_) {
        try {
          await request.response.close();
        } catch (_) {}
      }
    } on HttpException catch (error) {
      if (handle != null) {
        try {
          await handle.flush();
          await handle.close();
        } on Object {}
        handle = null;
      }
      _addLog(
        'HTTP-поток загрузки ${reservedName ?? 'файла'} прерван; .part сохранён ($bytesWritten байт в этом запросе): $error',
        level: 'warning',
      );
      try {
        try {
          await _jsonResponse(request, HttpStatus.ok, {
            'ok': false,
            'error': 'connection_interrupted',
            'bytesWritten': bytesWritten,
          });
        } on Object {}
      } catch (_) {
        try {
          await request.response.close();
        } catch (_) {}
      }
    } on Object catch (error) {
      if (handle != null) {
        try {
          await handle.flush();
          await handle.close();
        } on Object {}
        handle = null;
      }
      try {
        await _jsonResponse(request, HttpStatus.internalServerError, {
          'ok': false,
          'error': error.toString(),
          'bytesWritten': bytesWritten,
        });
      } catch (_) {
        try {
          await request.response.close();
        } catch (_) {}
      }
    } finally {
      if (reservedLockName != null) _uploadsInProgress.remove(reservedLockName);
    }
  }

  Future<void> _handleCancelUpload(HttpRequest request) async {
    try {
      final rawName = request.uri.queryParameters['name'];
      if (rawName == null) throw const FormatException('Missing name.');
      final name = _safeFileName(rawName, decode: false);
      final uploadId = _requiredUploadId(
        request.uri.queryParameters['uploadId'],
      );
      final lockName = Platform.isWindows ? name.toLowerCase() : name;
      if (_uploadsInProgress.contains(lockName)) {
        await _jsonResponse(request, HttpStatus.conflict, {
          'ok': false,
          'error': 'upload_in_progress_try_again',
        });
        return;
      }
      final directory = _resolvedDropDirectory ?? await _resolveDropDirectory();
      final metadataFile = _uploadMetadataFile(directory, name);
      final completedFile = _completedUploadMetadataFile(directory, name);
      final completed = await _readUploadMetadata(completedFile);
      if (completed != null && completed['uploadId'] == uploadId) {
        await _jsonResponse(request, HttpStatus.conflict, {
          'ok': false,
          'error': 'upload_already_completed',
        });
        return;
      }
      final metadata = await _readUploadMetadata(metadataFile);
      if (metadata == null || metadata['uploadId'] != uploadId) {
        // If a sidecar was lost/corrupted, a user-initiated DELETE may still
        // remove the orphan .part; it never deletes a published destination.
        final orphanPart = _partialUploadFile(directory, name);
        if (metadata == null &&
            await FileSystemEntity.type(orphanPart.path, followLinks: false) ==
                FileSystemEntityType.file) {
          await orphanPart.delete();
          await _jsonResponse(request, HttpStatus.ok, {
            'ok': true,
            'cancelled': true,
            'name': name,
            'orphanPartial': true,
          });
          _addLog(
            'Осиротевший частичный файл $name удалён явной командой отмены.',
            level: 'warning',
          );
          return;
        }
        await _jsonResponse(request, HttpStatus.conflict, {
          'ok': false,
          'error': 'upload_identity_mismatch',
        });
        return;
      }
      final part = _partialUploadFile(directory, name);
      if (await FileSystemEntity.type(part.path, followLinks: false) ==
          FileSystemEntityType.file) {
        await part.delete();
      }
      await metadataFile.delete();
      await _jsonResponse(request, HttpStatus.ok, {
        'ok': true,
        'cancelled': true,
        'name': name,
      });
      _addLog(
        'Частичная загрузка $name отменена клиентом и удалена.',
        level: 'warning',
      );
    } on FormatException catch (error) {
      await _jsonResponse(request, HttpStatus.badRequest, {
        'ok': false,
        'error': error.message,
      });
    } on Object catch (error) {
      try {
        await _jsonResponse(request, HttpStatus.internalServerError, {
          'ok': false,
          'error': error.toString(),
        });
      } catch (_) {
        try {
          await request.response.close();
        } catch (_) {}
      }
    }
  }

  Future<void> _handleDownload(HttpRequest request) async {
    try {
      final rawName = request.uri.queryParameters['name'];
      if (rawName == null) throw const FormatException('Missing name.');
      final name = _safeFileName(rawName, decode: false);
      final directory = _resolvedDropDirectory ?? await _resolveDropDirectory();
      final file = File('${directory.path}${Platform.pathSeparator}$name');
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        await _jsonResponse(request, HttpStatus.notFound, {
          'ok': false,
          'error': 'File not found.',
        });
        return;
      }
      final stat = await file.stat();
      final size = stat.size;
      var start = 0;
      final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
      if (rangeHeader != null) {
        if (size == 0) {
          request.response
            ..statusCode = HttpStatus.requestedRangeNotSatisfiable
            ..headers.set(HttpHeaders.contentRangeHeader, 'bytes */0')
            ..headers.set('Accept-Ranges', 'bytes')
            ..headers.contentLength = 0;
          await request.response.close();
          return;
        }
        final match = RegExp(r'^bytes=(\d+)-$').firstMatch(rangeHeader.trim());
        if (match == null) {
          request.response
            ..statusCode = HttpStatus.requestedRangeNotSatisfiable
            ..headers.set(HttpHeaders.contentRangeHeader, 'bytes */$size')
            ..headers.set('Accept-Ranges', 'bytes')
            ..headers.contentLength = 0;
          await request.response.close();
          return;
        }
        start = int.parse(match.group(1)!);
        if (start >= size && !(start == 0 && size == 0)) {
          request.response
            ..statusCode = HttpStatus.requestedRangeNotSatisfiable
            ..headers.set(HttpHeaders.contentRangeHeader, 'bytes */$size')
            ..headers.set('Accept-Ranges', 'bytes')
            ..headers.contentLength = 0;
          await request.response.close();
          return;
        }
      }
      final remaining = size - start;
      final response = request.response
        ..persistentConnection = true
        ..statusCode = rangeHeader == null
            ? HttpStatus.ok
            : HttpStatus.partialContent
        ..headers.contentType = ContentType.binary
        ..headers.contentLength = remaining
        ..headers.set('Accept-Ranges', 'bytes')
        ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
        ..headers.set('X-Content-Type-Options', 'nosniff')
        ..headers.set(
          'Content-Disposition',
          "attachment; filename*=UTF-8''${Uri.encodeComponent(name)}",
        );
      if (rangeHeader != null)
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-${size - 1}/$size',
        );
      await file.openRead(start, size).pipe(response);
      _addLog(
        'Файл $name отправлен клиенту с байта $start ($remaining байт).',
        level: 'success',
      );
    } on FormatException catch (error) {
      try {
        await _jsonResponse(request, HttpStatus.badRequest, {
          'ok': false,
          'error': error.message,
        });
      } catch (_) {
        try {
          await request.response.close();
        } catch (_) {}
      }
    } on Object catch (error) {
      try {
        await _jsonResponse(request, HttpStatus.internalServerError, {
          'ok': false,
          'error': error.toString(),
        });
      } catch (_) {
        try {
          await request.response.close();
        } catch (_) {}
      }
    }
  }

  Future<void> _handleGesture(
    WebSocket socket,
    Map<String, dynamic> message,
  ) async {
    if (!HostPlatformBridge.isSupported) {
      _addLog(
        'Получен жест ${message['action']} — desktop-хост принимает события только в журнал.',
        level: 'warning',
      );
      _sendTo(socket, {
        'type': 'ack',
        'event': 'gesture',
        'accepted': false,
        'note': 'Android Accessibility is required for remote touch injection.',
      });
      return;
    }
    final action = (message['action'] ?? '').toString();
    final x = _normalisedCoordinate(message['x']);
    final y = _normalisedCoordinate(message['y']);
    final endX = message.containsKey('endX')
        ? _normalisedCoordinate(message['endX'])
        : null;
    final endY = message.containsKey('endY')
        ? _normalisedCoordinate(message['endY'])
        : null;
    if (action != 'tap' && action != 'swipe')
      throw const FormatException('Gesture must be tap or swipe.');
    if (action == 'swipe' && (endX == null || endY == null))
      throw const FormatException('Swipe requires endX/endY.');
    final duration =
        ((message['durationMs'] as num?)?.toInt().clamp(80, 1500) ?? 250)
            .toInt();
    final accepted = await HostPlatformBridge.dispatchGesture(
      action: action,
      x: x,
      y: y,
      endX: endX,
      endY: endY,
      durationMs: duration,
    );
    _addLog(
      'Жест $action ${accepted ? 'выполнен' : 'отклонён'} через Accessibility.',
      level: accepted ? 'success' : 'warning',
    );
    _sendTo(socket, {'type': 'ack', 'event': 'gesture', 'accepted': accepted});
  }

  double _normalisedCoordinate(dynamic raw) {
    if (raw is! num)
      throw const FormatException('Gesture coordinates must be numbers.');
    final value = raw.toDouble();
    if (!value.isFinite || value < 0 || value > 1)
      throw const FormatException(
        'Gesture coordinates must be between 0 and 1.',
      );
    return value;
  }

  Future<void> _handleGlobalAction(
    WebSocket socket,
    Map<String, dynamic> message,
  ) async {
    final action = (message['action'] ?? '').toString();
    const allowed = {'back', 'home', 'recents'};
    if (!allowed.contains(action))
      throw const FormatException('Global action is not allowed.');
    final accepted = HostPlatformBridge.isSupported
        ? await HostPlatformBridge.performGlobalAction(action)
        : false;
    _addLog(
      'Системное действие $action ${accepted ? 'выполнено' : 'не выполнено'}.',
      level: accepted ? 'success' : 'warning',
    );
    _sendTo(socket, {'type': 'ack', 'event': 'global', 'accepted': accepted});
  }

  Map<String, Object?> _telemetry() => {
    'hostName': hostName,
    'os': operatingSystem,
    'uptimeSeconds': _uptime.elapsed.inSeconds,
    'activeSessions': _clients.length,
    'captureEnabled': _captureEnabled,
    'accessibilityControl': HostPlatformBridge.isSupported,
    'remoteTerminalEnabled': _remoteTerminalEnabled,
    ..._telemetryMetrics,
    'timestamp': DateTime.now().toUtc().toIso8601String(),
  };

  Future<void> _sendTelemetryToSocket(WebSocket socket) async {
    await _refreshTelemetryMetrics();
    if (_clients.contains(socket))
      _sendTo(socket, {'type': 'telemetry', ..._telemetry()});
  }

  Future<void> _refreshTelemetryMetrics() {
    final pending = _telemetryRefreshFuture;
    if (pending != null) return pending;
    late final Future<void> refresh;
    refresh = () async {
      try {
        _telemetryMetrics = await _telemetryCollector.collect();
      } on Object catch (error) {
        _addLog('Сбор телеметрии: $error', level: 'warning');
      } finally {
        if (identical(_telemetryRefreshFuture, refresh)) {
          _telemetryRefreshFuture = null;
        }
      }
    }();
    _telemetryRefreshFuture = refresh;
    return refresh;
  }

  Future<void> _broadcastTelemetry() async {
    if (_telemetryBroadcastInProgress || (_server == null && _clients.isEmpty))
      return;
    _telemetryBroadcastInProgress = true;
    try {
      await _refreshTelemetryMetrics();
      if (_server != null || _clients.isNotEmpty) {
        _broadcastJson({'type': 'telemetry', ..._telemetry()});
      }
    } finally {
      _telemetryBroadcastInProgress = false;
    }
  }

  void _broadcastJson(Map<String, Object?> data) {
    final encoded = jsonEncode(data);
    for (final client in _clients.toList()) {
      try {
        client.add(encoded);
      } on Object {
        _clients.remove(client);
      }
    }
  }

  void _broadcastEncoded(String encoded) {
    for (final client in _clients.toList()) {
      try {
        client.add(encoded);
      } on Object {
        _clients.remove(client);
      }
    }
  }

  void _sendTo(WebSocket socket, Map<String, Object?> data) {
    try {
      socket.add(jsonEncode(data));
    } on Object {
      _clients.remove(socket);
    }
  }

  Future<void> _broadcastFrame(Uint8List bytes, String mimeType) async {
    if (!_captureEnabled || bytes.isEmpty) return;
    try {
      // Compression, scaling, base64 encoding and the large JSON envelope all
      // happen on the worker isolate; the host/UI isolate only fans out a String.
      final encodedFrame = await Isolate.run(
        () => _prepareFrameForWire(bytes, mimeType),
      );
      if (!_captureEnabled) return;
      _broadcastEncoded(encodedFrame);
    } on Object catch (error) {
      _addLog('Кадр не отправлен: $error', level: 'warning');
    }
  }

  void _scheduleNextDesktopCapture() {
    _desktopCaptureTimer?.cancel();
    if (!_captureEnabled) return;
    // Delay begins after the previous capture completes; processes never stack.
    _desktopCaptureTimer = Timer(const Duration(seconds: 3), () async {
      if (!_captureEnabled) return;
      await _captureDesktopFrame();
      _scheduleNextDesktopCapture();
    });
  }

  Future<void> _captureDesktopFrame() async {
    if (!_captureEnabled || _isCapturingFrame) return;
    _isCapturingFrame = true;
    try {
      if (Platform.isWindows) {
        final temp = await Directory.systemTemp.createTemp(
          'black-hydra-capture-',
        );
        final output = File('${temp.path}${Platform.pathSeparator}screen.jpg');
        try {
          final script = r'''
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
$bitmap = New-Object System.Drawing.Bitmap($bounds.Width, $bounds.Height)
$graphics = [System.Drawing.Graphics]::FromImage($bitmap)
$graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
$bitmap.Save($env:HYDRA_CAPTURE_FILE, [System.Drawing.Imaging.ImageFormat]::Jpeg)
$graphics.Dispose()
$bitmap.Dispose()
''';
          final result = await _runBoundedProcess(
            'powershell.exe',
            <String>[
              '-NoProfile',
              '-NonInteractive',
              '-STA',
              '-Command',
              script,
            ],
            environment: <String, String>{'HYDRA_CAPTURE_FILE': output.path},
            timeout: const Duration(seconds: 5),
          );
          if (result.timedOut ||
              result.exitCode != 0 ||
              !await output.exists()) {
            throw ProcessException(
              'powershell.exe',
              const [],
              result.stderr.isEmpty ? 'Тайм-аут захвата.' : result.stderr,
            );
          }
          await _broadcastFrame(await output.readAsBytes(), 'image/jpeg');
        } finally {
          await temp.delete(recursive: true);
        }
      } else if (Platform.isLinux) {
        await _captureLinuxDesktopFrame();
      } else if (Platform.isMacOS) {
        final temp = await Directory.systemTemp.createTemp(
          'black-hydra-macos-capture-',
        );
        final output = File('${temp.path}${Platform.pathSeparator}screen.jpg');
        try {
          final capture = await _runBoundedProcess(
            '/usr/sbin/screencapture',
            <String>['-x', '-t', 'jpg', output.path],
            timeout: const Duration(seconds: 3),
          );
          if (capture.timedOut ||
              capture.exitCode != 0 ||
              !await output.exists() ||
              await output.length() == 0) {
            throw ProcessException(
              '/usr/sbin/screencapture',
              const [],
              capture.stderr.isEmpty
                  ? 'Захват не выполнен или истёк тайм-аут.'
                  : capture.stderr,
            );
          }
          await _broadcastFrame(await output.readAsBytes(), 'image/jpeg');
        } finally {
          await temp.delete(recursive: true);
        }
      }
    } on ProcessException catch (error) {
      // A transient compositor/tool failure must not permanently turn sharing
      // off. The one-shot scheduler retries after its cooldown without stacking
      // another process on top of the current attempt.
      _addLog(
        'Захват рабочего стола не удался; повтор через паузу: ${error.message}',
        level: 'warning',
      );
    } on Object catch (error) {
      _addLog('Ошибка захвата рабочего стола: $error', level: 'error');
    } finally {
      // Previously this flag was reset only by the Spectacle fallback branch.
      _isCapturingFrame = false;
    }
  }

  Future<void> _captureLinuxDesktopFrame() async {
    final temp = await Directory.systemTemp.createTemp(
      'black-hydra-linux-capture-',
    );
    try {
      final raw = File('${temp.path}${Platform.pathSeparator}kwin.raw');
      final jpeg = File('${temp.path}${Platform.pathSeparator}kwin.jpg');
      final sessionType = (Platform.environment['XDG_SESSION_TYPE'] ?? '')
          .toLowerCase();
      final desktop =
          '${Platform.environment['XDG_CURRENT_DESKTOP'] ?? ''} ${Platform.environment['KDE_FULL_SESSION'] ?? ''}'
              .toLowerCase();
      final isKdeWayland =
          sessionType == 'wayland' &&
          (desktop.contains('kde') ||
              Platform.environment.containsKey('KDE_FULL_SESSION'));

      if (isKdeWayland && await _captureKWinScreenShot2(raw, jpeg)) {
        await _broadcastFrame(await jpeg.readAsBytes(), 'image/jpeg');
        return;
      }

      // wlroots compositors (including Hyprland) expose the small `grim` tool.
      // KDE uses KWin ScreenShot2 first and goes straight to Spectacle on failure.
      if (!isKdeWayland) {
        try {
          final grim = await _runBoundedProcess('grim', const <String>[
            '-t',
            'jpeg',
            '-',
          ], timeout: const Duration(seconds: 3));
          if (!grim.timedOut && grim.exitCode == 0 && grim.stdout.isNotEmpty) {
            await _broadcastFrame(
              Uint8List.fromList(grim.stdout),
              'image/jpeg',
            );
            return;
          }
        } on ProcessException {
          // grim is not installed; use the KDE/X11 fallback below.
        }
      }

      final output = File('${temp.path}${Platform.pathSeparator}screen.png');
      final spectacle = await _runBoundedProcess('spectacle', <String>[
        '-i',
        '-f',
        '-b',
        '-n',
        '-o',
        output.path,
      ], timeout: const Duration(seconds: 3));
      await Future<void>.delayed(const Duration(milliseconds: 350));
      if (spectacle.timedOut ||
          spectacle.exitCode != 0 ||
          !await output.exists() ||
          await output.length() == 0) {
        throw ProcessException(
          'spectacle',
          const <String>['-i', '-f', '-b', '-n', '-o'],
          spectacle.stderr.isEmpty
              ? 'KWin ScreenShot2 / grim / spectacle недоступны. Проверь разрешения захвата и наличие ffmpeg.'
              : spectacle.stderr,
        );
      }
      await _broadcastFrame(await output.readAsBytes(), 'image/png');
    } finally {
      await temp.delete(recursive: true);
    }
  }

  Future<bool> _captureKWinScreenShot2(File raw, File jpeg) async {
    // ScreenShot2's final parameter is a D-Bus Unix-FD handle (type "h"),
    // not the shell's numeric descriptor. The bundled GIO helper sends the FD
    // list correctly and waits at most 2.5 seconds for the compositor reply.
    final executableDirectory = File(Platform.resolvedExecutable).parent.path;
    final helper = File(
      '$executableDirectory${Platform.pathSeparator}black_hydra_kwin_capture',
    );
    if (!await helper.exists()) return false;

    _ProcessOutcome result;
    try {
      result = await _runBoundedProcess(helper.path, <String>[
        raw.path,
      ], timeout: const Duration(seconds: 3));
    } on Object {
      return false;
    }
    if (result.timedOut ||
        result.exitCode != 0 ||
        !await raw.exists() ||
        await raw.length() == 0)
      return false;
    final metadata = utf8.decode(result.stdout, allowMalformed: true);
    int? readNumber(String key) {
      final match = RegExp("['\"]$key['\"]\\s*:\\s*<?(?:uint32\\s+)?(\\d+)")
          .firstMatch(metadata);
      return match == null ? null : int.tryParse(match.group(1)!);
    }

    final width = readNumber('width');
    final height = readNumber('height');
    final stride = readNumber('stride');
    final format = readNumber('format');
    if (width == null ||
        height == null ||
        stride == null ||
        format == null ||
        width < 1 ||
        height < 1 ||
        stride < width * 4)
      return false;
    final pixelFormat = switch (format) {
      4 => 'bgr0',
      5 || 6 => 'bgra',
      16 => 'rgb0',
      17 || 18 => 'rgba',
      _ => null,
    };
    if (pixelFormat == null || stride != width * 4) return false;

    // KWin sends the D-Bus reply before its worker thread finishes writing the
    // raw frame to the passed FD. Wait for the advertised byte count rather
    // than racing ffmpeg against that asynchronous writer.
    final expectedBytes = stride * height;
    if (expectedBytes <= 0 || expectedBytes > 256 * 1024 * 1024) return false;
    final writeDeadline = DateTime.now().add(const Duration(seconds: 1));
    while (DateTime.now().isBefore(writeDeadline)) {
      if (await raw.length() >= expectedBytes) break;
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    if (await raw.length() < expectedBytes) return false;

    // Raw pixel conversion/JPEG compression runs away from the Flutter UI
    // isolate as well; only the small metadata and completion checks stay here.
    return Isolate.run<bool>(
      () => _convertKWinRawToJpegInBackground(
        raw.path,
        jpeg.path,
        width,
        height,
        pixelFormat,
      ),
    );
  }

  void _addLog(String message, {String level = 'info'}) {
    _logs.insert(0, HydraHostLogEntry(DateTime.now(), message, level: level));
    if (_logs.length > 120) _logs.removeRange(120, _logs.length);
    if (_disposed || _logNotifyTimer?.isActive == true) return;
    _logNotifyTimer = Timer(const Duration(milliseconds: 120), () {
      _logNotifyTimer = null;
      if (!_disposed) notifyListeners();
    });
  }

  static const Set<String> _allowedCharacters = {
    'a',
    'b',
    'c',
    'd',
    'e',
    'f',
    'g',
    'h',
    'i',
    'j',
    'k',
    'l',
    'm',
    'n',
    'o',
    'p',
    'q',
    'r',
    's',
    't',
    'u',
    'v',
    'w',
    'x',
    'y',
    'z',
    'A',
    'B',
    'C',
    'D',
    'E',
    'F',
    'G',
    'H',
    'I',
    'J',
    'K',
    'L',
    'M',
    'N',
    'O',
    'P',
    'Q',
    'R',
    'S',
    'T',
    'U',
    'V',
    'W',
    'X',
    'Y',
    'Z',
    '0',
    '1',
    '2',
    '3',
    '4',
    '5',
    '6',
    '7',
    '8',
    '9',
    '-',
    '=',
    '[',
    ']',
    ';',
    "'",
    ',',
    '.',
    '/',
    '\\',
    '`',
    '~',
    '|',
    '*',
    '+',
    '−',
  };

  static const Set<String> _allowedKeys = {
    'Esc',
    'Tab',
    'Enter',
    'Backspace',
    'Delete',
    'Insert',
    'Home',
    'End',
    'PageUp',
    'PageDown',
    'ArrowUp',
    'ArrowDown',
    'ArrowLeft',
    'ArrowRight',
    'Ctrl',
    'Alt',
    'Shift',
    'Meta',
    'Win',
    'Space',
    'CapsLock',
    'NumLock',
    'Menu',
    'Numpad0',
    'Numpad1',
    'Numpad2',
    'Numpad3',
    'Numpad4',
    'Numpad5',
    'Numpad6',
    'Numpad7',
    'Numpad8',
    'Numpad9',
    'NumpadDivide',
    'NumpadMultiply',
    'NumpadSubtract',
    'NumpadAdd',
    'NumpadDecimal',
    'NumpadEnter',
    'F1',
    'F2',
    'F3',
    'F4',
    'F5',
    'F6',
    'F7',
    'F8',
    'F9',
    'F10',
    'F11',
    'F12',
    'PrintScreen',
  };

  static const String _panelHtml = r'''<!doctype html>
<html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no"><meta name="theme-color" content="#0a0a0f"><title>BLACK HYDRA NODE</title>
<style>
:root{color-scheme:dark;--bg:#0a0a0f;--panel:#15121c;--line:#3a2850;--violet:#9d4edd;--bright:#c084fc;--muted:#a99bb8}*{box-sizing:border-box}body{margin:0;background:radial-gradient(circle at 50% -10%,#2b1247 0,#0a0a0f 45%);color:#f7f0ff;font:15px system-ui,Segoe UI,Arial}header{padding:18px 20px;border-bottom:1px solid var(--line);display:flex;align-items:center;justify-content:space-between;gap:12px}h1{font-size:18px;letter-spacing:1.6px;margin:0}small,.muted{color:var(--muted)}main{max-width:1100px;margin:auto;padding:16px;display:grid;grid-template-columns:1.4fr .8fr;gap:14px}.card{background:#15121ceF;border:1px solid var(--line);border-radius:16px;padding:14px;min-width:0}.stats{display:grid;grid-template-columns:repeat(4,1fr);gap:8px}.stat{background:#21172e;border-radius:12px;padding:10px}.stat b{display:block;color:var(--bright);font-size:19px;overflow-wrap:anywhere}.screen{width:100%;min-height:180px;max-height:62vh;object-fit:contain;background:#050408;border:1px solid #392451;border-radius:12px;touch-action:none}.toolbar,.keys{display:flex;flex-wrap:wrap;gap:7px;margin-top:10px}button,input{font:inherit;border:1px solid #5b3b7c;border-radius:10px;background:#231832;color:#fff;padding:9px 12px}button:active{background:#512a78}input{width:100%;background:#0d0a12}.log{height:320px;overflow:auto;background:#08070b;border-radius:10px;padding:10px;font:12px ui-monospace,monospace}.log p{margin:0 0 8px;overflow-wrap:anywhere}.ok{color:#86efac}.warn{color:#fbbf24}.error{color:#fca5a5}.bottom{padding:0 16px 20px;color:var(--muted);font-size:12px}@media(max-width:760px){main{grid-template-columns:1fr}.stats{grid-template-columns:repeat(2,1fr)}.screen{min-height:220px}}
</style></head><body>
<header><div><h1>BLACK HYDRA <span style="color:#c084fc">NODE</span></h1><small>Защищённая панель узла</small></div><div id="status" class="muted">Подключение…</div></header>
<main><section class="card"><h2>Экран устройства</h2><img id="screen" class="screen" alt="Захват экрана ещё не включён"><div id="inputHint" class="muted" style="font-size:12px;margin-top:7px">Ожидание сведений о хосте…</div><div class="toolbar"><button data-global="back">Назад</button><button data-global="home">Домой</button><button data-global="recents">Недавние</button></div><h3>Клавиши</h3><div class="keys" id="keys"></div><h3>Текст</h3><input id="text" placeholder="Текст для активного поля Android"><div class="toolbar"><button id="sendText">Отправить текст</button><button id="ping">Проверить канал</button></div></section>
<section class="card"><h2>Телеметрия</h2><div class="stats"><div class="stat"><small>Устройство</small><b id="host">—</b></div><div class="stat"><small>ОС</small><b id="os">—</b></div><div class="stat"><small>Аптайм узла</small><b id="uptime">0 с</b></div><div class="stat"><small>Сессии</small><b id="sessions">0</b></div></div><h3>Живой журнал событий</h3><div class="log" id="log"><p class="muted">Ожидание событий…</p></div></section></main>
<div class="bottom">BLACK HYDRA · Только авторизованные подключения. Для внешней сети используй HTTPS reverse proxy или VPN; не публикуй HTTP 8088 напрямую.</div>
<script>
(()=>{const q=new URLSearchParams(location.search);const token=q.get('token')||location.hash.slice(1);if(!token){document.getElementById('status').textContent='Нет токена';return;}history.replaceState(null,'',location.pathname);const wsProto=location.protocol==='https:'?'wss:':'ws:';const ws=new WebSocket(wsProto+'//'+location.host+'/ws?token='+encodeURIComponent(token));const $=id=>document.getElementById(id);let remoteOs='';ws.onopen=()=>{$('status').textContent='● Подключено';$('status').className='ok';addLog('WebSocket соединение установлено','ok')};ws.onclose=()=>{$('status').textContent='Отключено';$('status').className='warn';addLog('Канал закрыт','warn')};ws.onerror=()=>addLog('Ошибка WebSocket','error');function addLog(t,c=''){const p=document.createElement('p');p.className=c;p.textContent=new Date().toLocaleTimeString()+' '+t;$('log').prepend(p);while($('log').children.length>80)$('log').lastChild.remove()}ws.onmessage=e=>{try{const m=JSON.parse(e.data);if(m.type==='telemetry'){ $('host').textContent=m.hostName||'—';$('os').textContent=m.os||'—';$('uptime').textContent=(m.uptimeSeconds||0)+' с';$('sessions').textContent=m.activeSessions??0;remoteOs=(m.os||'').toLowerCase();const androidHost=remoteOs==='android';$('inputHint').textContent=androidHost?'Касания, свайпы, Back/Home/Recents и вставка текста выполняются через вручную включённую Android Accessibility.':'На desktop клавиши и текст внедряются через ydotool/wtype или Win32; для движения мыши используй клиент BLACK HYDRA с режимом тачпада. На Android жесты работают через вручную включённую Accessibility.';document.querySelectorAll('[data-global]').forEach(b=>b.disabled=!androidHost);img.style.cursor=androidHost?'crosshair':'default';}else if(m.type==='frame'){$('screen').src='data:'+(m.mime||'image/jpeg')+';base64,'+m.data;}else if(m.type==='ack'){addLog('Подтверждение: '+m.event+(m.accepted===false?' (не выполнено)':''),'ok')}else if(m.type==='error'){addLog(m.message,'error')}else if(m.type==='pong'){addLog('Канал отвечает','ok')}}catch(_){addLog('Получено непонятное сообщение','warn')}};
function send(o){if(ws.readyState===WebSocket.OPEN)ws.send(JSON.stringify(o));else addLog('Нет соединения','error')}
const keys=['Esc','Tab','Ctrl','Alt','Shift','Meta','CapsLock','NumLock','Menu','Insert','Home','End','PageUp','PageDown','PrintScreen','F1','F2','F3','F4','F5','F6','F7','F8','F9','F10','F11','F12','ArrowUp','ArrowDown','ArrowLeft','ArrowRight','Enter','Backspace','Delete'];keys.forEach(k=>{const b=document.createElement('button');b.textContent=k;b.onpointerdown=e=>{e.preventDefault();send({type:'key',key:k,down:true})};b.onpointerup=e=>{e.preventDefault();send({type:'key',key:k,down:false})};$('keys').appendChild(b)});document.querySelectorAll('[data-global]').forEach(b=>b.onclick=()=>send({type:'global',action:b.dataset.global}));$('sendText').onclick=()=>{const t=$('text').value;if(t){send({type:'text',text:t});$('text').value=''}};$('ping').onclick=()=>send({type:'ping'});
let start=null;const img=$('screen');function imagePoint(e){const rect=img.getBoundingClientRect();const nw=img.naturalWidth||rect.width;const nh=img.naturalHeight||rect.height;const scale=Math.min(rect.width/nw,rect.height/nh);const rw=nw*scale;const rh=nh*scale;const ox=(rect.width-rw)/2;const oy=(rect.height-rh)/2;return{x:Math.max(0,Math.min(1,(e.clientX-rect.left-ox)/rw)),y:Math.max(0,Math.min(1,(e.clientY-rect.top-oy)/rh))}}img.onpointerdown=e=>{if(remoteOs!=='android'||!img.naturalWidth)return;start=imagePoint(e);img.setPointerCapture(e.pointerId)};img.onpointerup=e=>{if(remoteOs!=='android'||!start)return;const end=imagePoint(e);const distance=Math.hypot(end.x-start.x,end.y-start.y);if(distance<.03)send({type:'gesture',action:'tap',x:start.x,y:start.y});else send({type:'gesture',action:'swipe',x:start.x,y:start.y,endX:end.x,endY:end.y,durationMs:300});start=null};})();
</script></body></html>''';

  @override
  void dispose() {
    _disposed = true;
    _logNotifyTimer?.cancel();
    _logNotifyTimer = null;
    unawaited(stop());
    super.dispose();
  }
}
