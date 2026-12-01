import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

/// Upload progress reports bytes streamed to the HTTP request and is clamped
/// back to the host's durable offset on resume. Download progress reports bytes
/// written to the local .part file.
class HydraFileTransferProgress {
  const HydraFileTransferProgress({
    required this.direction,
    required this.fileName,
    required this.transferredBytes,
    required this.totalBytes,
    required this.bytesPerSecond,
    required this.status,
  });

  final String direction;
  final String fileName;
  final int transferredBytes;
  final int totalBytes;
  final double bytesPerSecond;
  final String status;

  double get fraction {
    if (totalBytes <= 0) return 0;
    return (transferredBytes / totalBytes).clamp(0.0, 1.0);
  }
}

typedef HydraTransferProgressCallback = void Function(HydraFileTransferProgress progress);
typedef HydraTransferStatusCallback = void Function(String status);

class HydraTransferCancelled implements Exception {
  const HydraTransferCancelled();
  @override
  String toString() => 'Передача отменена пользователем.';
}

class _HttpStatusException extends HttpException {
  _HttpStatusException(this.statusCode, String message, {Uri? uri}) : super(message, uri: uri);
  final int statusCode;
}

class _TransferControl {
  bool cancelled = false;
  HttpClientRequest? request;
  String? uploadId;
  String? partialPath;
  final Completer<void> finished = Completer<void>();
}

Map<String, dynamic> _decodeSocketEnvelope(String raw) {
  final decoded = jsonDecode(raw);
  if (decoded is! Map) return <String, dynamic>{};
  final parsed = Map<String, dynamic>.from(decoded);
  if (parsed['type'] == 'frame' && parsed['data'] is String) {
    parsed['bytes'] = Uint8List.fromList(base64Decode(parsed['data'] as String));
    parsed.remove('data');
  }
  return parsed;
}

/// Authenticated client for the embedded BLACK HYDRA HTTP/WebSocket node.
/// Large file transfers use fixed-size HTTP chunks and durable resume offsets.
class HydraRemoteClient {
  HydraRemoteClient({HttpClient? httpClient}) : _http = httpClient ?? HttpClient() {
    _http
      ..connectionTimeout = const Duration(seconds: 20)
      ..idleTimeout = Duration.zero;
  }

  static const int uploadChunkBytes = 12 * 1024 * 1024;
  static const int diskWriteChunkBytes = 64 * 1024;
  static const Duration retryDelay = Duration(seconds: 3);
  static const int maxConsecutiveUploadRetries = 6;

  final HttpClient _http;
  WebSocket? _socket;
  StreamSubscription<dynamic>? _socketSubscription;
  final StreamController<Map<String, dynamic>> _events =
      StreamController<Map<String, dynamic>>.broadcast();
  final Map<String, Completer<Map<String, dynamic>>> _pending = {};
  final Map<String, _TransferControl> _activeTransfers = {};
  final Map<String, String> _failedUploadIds = <String, String>{};
  Uri? _baseUri;
  String? _token;
  int _requestCounter = 0;
  Future<void> _socketMessageQueue = Future<void>.value();
  bool _closed = false;

  bool get isConnected => _socket?.readyState == WebSocket.open;
  Stream<Map<String, dynamic>> get events => _events.stream;

  Future<void> connect({required String serverUrl, required String token}) async {
    if (_closed) throw StateError('Этот клиент уже закрыт. Создай новый экземпляр.');
    final parsed = Uri.parse(serverUrl.trim());
    if (!parsed.hasAuthority || parsed.host.isEmpty || !{'http', 'https'}.contains(parsed.scheme)) {
      throw FormatException('Укажи URL узла в формате http://192.168.1.10:8088');
    }
    if (token.trim().length < 32) {
      throw const FormatException('Токен узла должен содержать не менее 32 символов.');
    }
    await disconnect();
    await _socketMessageQueue;
    _baseUri = parsed.replace(path: '', query: null, fragment: '');
    _token = token.trim();
    final wsUri = _baseUri!.replace(
      scheme: parsed.scheme == 'https' ? 'wss' : 'ws',
      path: '/ws',
      query: null,
      fragment: null,
    );
    final socket = await WebSocket.connect(
      wsUri.toString(),
      headers: {'Authorization': 'Bearer ${_token!}'},
    ).timeout(const Duration(seconds: 10));
    socket.pingInterval = const Duration(seconds: 20);
    _socket = socket;
    _socketSubscription = socket.listen(
      _handleSocketMessage,
      onError: (Object error, StackTrace stack) {
        _events.add({'type': 'connection_error', 'message': error.toString()});
        _failPending(error);
      },
      onDone: () {
        _events.add({'type': 'connection_closed'});
        _failPending(StateError('Соединение с BLACK HYDRA закрыто.'));
      },
      cancelOnError: false,
    );
    _events.add({'type': 'connection_open'});
  }

  void _handleSocketMessage(dynamic raw) {
    if (raw is! String || raw.length > 8 * 1024 * 1024) return;
    // WebSocket delivers frames in order, but async isolate jobs can complete
    // out of order. Queue them so replies, telemetry and screen frames preserve
    // their original wire order while expensive JSON/base64 work stays off UI.
    _socketMessageQueue = _socketMessageQueue.then((_) => _decodeAndDispatch(raw)).catchError((Object error) {
      _events.add({'type': 'protocol_error', 'message': 'Не удалось разобрать сообщение BLACK HYDRA: $error'});
    });
  }

  Future<void> _decodeAndDispatch(String raw) async {
    try {
      // Small ACK/telemetry/event messages are cheaper to parse inline. Only
      // large desktop frames pay the isolate startup cost, and their JSON plus
      // base64 payload are decoded together off the UI isolate.
      final isFrame = RegExp(r'"type"\s*:\s*"frame"').hasMatch(raw);
      final message = isFrame
          ? await Isolate.run<Map<String, dynamic>>(() => _decodeSocketEnvelope(raw))
          : _decodeSocketEnvelope(raw);
      if (message.isEmpty) return;
      final replyTo = message['replyTo']?.toString();
      if (replyTo != null && _pending.containsKey(replyTo)) {
        final completer = _pending.remove(replyTo)!;
        if (!completer.isCompleted) completer.complete(message);
      }
      _events.add(message);
    } on FormatException {
      _events.add({'type': 'protocol_error', 'message': 'Сервер прислал некорректный JSON.'});
    }
  }

  Future<Map<String, dynamic>> request(Map<String, Object?> payload,
      {Duration timeout = const Duration(seconds: 8)}) async {
    final socket = _socket;
    if (socket == null || socket.readyState != WebSocket.open) {
      throw StateError('Сначала подключись к узлу BLACK HYDRA.');
    }
    final id = '${DateTime.now().microsecondsSinceEpoch}-${_requestCounter++}';
    final completer = Completer<Map<String, dynamic>>();
    _pending[id] = completer;
    socket.add(jsonEncode({...payload, 'requestId': id}));
    try {
      return await completer.future.timeout(timeout);
    } finally {
      _pending.remove(id);
    }
  }

  Future<void> send(Map<String, Object?> payload) async {
    final socket = _socket;
    if (socket == null || socket.readyState != WebSocket.open) {
      throw StateError('Нет активного WebSocket-соединения.');
    }
    socket.add(jsonEncode(payload));
  }

  Uri _apiUri(String path, [Map<String, String>? query]) {
    final base = _baseUri;
    if (base == null || _token == null) throw StateError('Клиент не подключён.');
    return base.replace(path: path, queryParameters: query, fragment: null);
  }

  Future<Map<String, dynamic>> _readJsonResponse(HttpClientResponse response, Uri uri) async {
    final body = await utf8.decoder.bind(response).join();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final excerpt = body.substring(0, body.length.clamp(0, 2000).toInt());
      throw _HttpStatusException(response.statusCode, 'HTTP ${response.statusCode}: $excerpt', uri: uri);
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map) throw const FormatException('Сервер вернул неверный JSON.');
    final map = Map<String, dynamic>.from(decoded);
    if (map['ok'] == false) {
      throw HttpException(map['error']?.toString() ?? 'Сервер отклонил запрос.', uri: uri);
    }
    return map;
  }

  Future<Map<String, dynamic>> _httpJson(String method, String path,
      {Map<String, String>? query}) async {
    final uri = _apiUri(path, query);
    final request = await _http.openUrl(method, uri).timeout(const Duration(seconds: 20));
    request
      ..persistentConnection = true
      ..headers.set(HttpHeaders.authorizationHeader, 'Bearer ${_token!}')
      ..headers.set(HttpHeaders.acceptHeader, 'application/json');
    final response = await request.close().timeout(const Duration(minutes: 2));
    return _readJsonResponse(response, uri);
  }

  Future<void> setRemoteClipboard(String text) async {
    if (text.length > 500000) throw ArgumentError('Буфер обмена ограничен 500 000 символами.');
    final result = await request({'type': 'clipboard_set', 'text': text});
    if (result['ok'] != true) throw StateError(result['message']?.toString() ?? 'Не удалось обновить буфер хоста.');
  }

  Future<String> getRemoteClipboard() async {
    final result = await request({'type': 'clipboard_get'});
    if (result['ok'] != true) throw StateError(result['message']?.toString() ?? 'Не удалось прочитать буфер хоста.');
    return result['text']?.toString() ?? '';
  }

  Future<Map<String, dynamic>> runMacro(String action) => request({'type': 'macro', 'action': action});

  Future<Map<String, dynamic>> moveMouse(int dx, int dy) =>
      request({'type': 'mouse_move', 'dx': dx, 'dy': dy}, timeout: const Duration(seconds: 3));

  Future<Map<String, dynamic>> clickMouse(String button) async {
    final result = await request({'type': 'mouse_click', 'button': button}, timeout: const Duration(seconds: 3));
    if (result['ok'] != true) throw StateError(result['message']?.toString() ?? 'Хост не выполнил щелчок мыши.');
    return result;
  }

  Future<Map<String, dynamic>> scrollMouse(int deltaY) =>
      request({'type': 'mouse_scroll', 'deltaY': deltaY}, timeout: const Duration(seconds: 3));

  Future<Map<String, dynamic>> sendKey(String key, bool down) async {
    final result = await request({'type': 'key', 'key': key, 'down': down}, timeout: const Duration(seconds: 3));
    if (result['ok'] != true) throw StateError(result['message']?.toString() ?? 'Хост не выполнил клавиатурное событие.');
    return result;
  }

  Future<Map<String, dynamic>> sendText(String text) async {
    final result = await request({'type': 'text', 'text': text}, timeout: const Duration(seconds: 10));
    if (result['ok'] != true) throw StateError(result['message']?.toString() ?? 'Хост не выполнил ввод текста.');
    return result;
  }

  Future<Map<String, dynamic>> applyPhoneResolution({required int width, required int height, required String orientation}) async {
    final result = await request(
      <String, Object?>{'type': 'screen_resolution_apply', 'width': width, 'height': height, 'orientation': orientation},
      timeout: const Duration(seconds: 15),
    );
    if (result['ok'] != true) throw StateError(result['message']?.toString() ?? 'Хост не применил разрешение.');
    return result;
  }

  Future<Map<String, dynamic>> restoreOriginalResolution() async {
    final result = await request(const <String, Object?>{'type': 'screen_resolution_restore'}, timeout: const Duration(seconds: 15));
    if (result['ok'] != true) throw StateError(result['message']?.toString() ?? 'Хост не восстановил разрешение.');
    return result;
  }

  Future<Map<String, dynamic>> runTerminal({required String command, required String masterPassword}) async {
    if (command.trim().isEmpty || command.length > 2048) throw ArgumentError('Команда должна содержать 1–2048 символов.');
    if (masterPassword.length < 14) throw ArgumentError('Мастер-пароль должен содержать не менее 14 символов.');
    final result = await request(
      <String, Object?>{'type': 'terminal_run', 'command': command, 'masterPassword': masterPassword},
      timeout: const Duration(minutes: 2, seconds: 15),
    );
    if (result['ok'] != true) throw StateError(result['message']?.toString() ?? 'Удалённая команда не выполнена.');
    return result;
  }

  Future<List<Map<String, dynamic>>> listFiles() async {
    final result = await _httpJson('GET', '/api/files');
    final items = result['files'];
    if (items is! List) return const [];
    return items.whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList();
  }

  String _newUploadId() {
    final random = Random.secure();
    final bytes = List<int>.generate(24, (_) => random.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  bool _isRetryable(Object error) {
    if (error is _HttpStatusException) return error.statusCode == 408 || error.statusCode == 429 || error.statusCode >= 500;
    return error is SocketException || error is HttpException || error is TimeoutException || error is HandshakeException;
  }

  void _emitProgress(
    HydraTransferProgressCallback? callback, {
    required String direction,
    required String name,
    required int transferred,
    required int total,
    required Stopwatch stopwatch,
    required String status,
  }) {
    if (callback == null) return;
    final seconds = max(0.001, stopwatch.elapsedMicroseconds / Duration.microsecondsPerSecond);
    callback(HydraFileTransferProgress(
      direction: direction,
      fileName: name,
      transferredBytes: transferred,
      totalBytes: total,
      bytesPerSecond: transferred / seconds,
      status: status,
    ));
  }

  Future<Map<String, dynamic>> _getUploadStatus(String name, String uploadId, int total) =>
      _httpJson('GET', '/api/upload/status', query: <String, String>{
        'name': name,
        'uploadId': uploadId,
        'total': total.toString(),
      });

  /// Best-effort cleanup after a terminal upload failure. A new upload uses a
  /// new uploadId, so leaving the previous .part sidecar behind would prevent
  /// the same filename from being uploaded again. User cancellation has its
  /// own DELETE path in cancelTransfer and is deliberately excluded here.
  Future<void> _deleteFailedUpload(String name, String uploadId) async {
    Object? lastError;
    for (var attempt = 0; attempt < 3; attempt++) {
      HttpClientRequest? request;
      try {
        final uri = _apiUri('/api/upload', <String, String>{
          'name': name,
          'uploadId': uploadId,
        });
        request = await _http.openUrl('DELETE', uri).timeout(const Duration(seconds: 3));
        request.headers
          ..set(HttpHeaders.authorizationHeader, 'Bearer ${_token!}')
          ..set(HttpHeaders.acceptHeader, 'application/json');
        final response = await request.close().timeout(const Duration(seconds: 3));
        final body = await utf8.decoder.bind(response).join().timeout(const Duration(seconds: 2));
        if (response.statusCode >= 200 && response.statusCode < 300) return;
        if (response.statusCode == HttpStatus.conflict &&
            (body.contains('upload_already_completed') || body.contains('upload_identity_mismatch'))) return;
        if (response.statusCode == HttpStatus.conflict && body.contains('upload_in_progress_try_again')) {
          lastError = HttpException('Сервер ещё записывает последний фрагмент.', uri: uri);
          await Future<void>.delayed(const Duration(milliseconds: 350));
          continue;
        }
        throw HttpException('DELETE upload failed (${response.statusCode}): ${body.substring(0, body.length.clamp(0, 1000).toInt())}', uri: uri);
      } on Object catch (error) {
        request?.abort(const SocketException('Failed upload cleanup interrupted'));
        lastError = error;
        if (attempt < 2) await Future<void>.delayed(const Duration(milliseconds: 350));
      }
    }
    if (lastError != null) throw lastError;
  }

  Future<Map<String, dynamic>> _sendUploadChunk({
    required File file,
    required String name,
    required String uploadId,
    required int offset,
    required int total,
    required int chunkLength,
    required _TransferControl control,
    required HydraTransferProgressCallback? onProgress,
    required Stopwatch stopwatch,
  }) async {
    final uri = _apiUri('/api/upload', <String, String>{
      'name': name,
      'uploadId': uploadId,
      'offset': offset.toString(),
      'total': total.toString(),
    });
    final request = await _http.postUrl(uri).timeout(const Duration(seconds: 20));
    control.request = request;
    request
      ..persistentConnection = true
      ..contentLength = chunkLength
      ..headers.set(HttpHeaders.authorizationHeader, 'Bearer ${_token!}')
      ..headers.set(HttpHeaders.contentTypeHeader, 'application/octet-stream')
      ..headers.set('X-Content-Transfer', 'black-hydra-resumable-v1');
    var sentThisChunk = 0;
    try {
      if (control.cancelled) throw const HydraTransferCancelled();
      if (chunkLength > 0) {
        final source = file.openRead(offset, offset + chunkLength).map((chunk) {
          sentThisChunk += chunk.length;
          _emitProgress(onProgress,
              direction: 'upload',
              name: name,
              transferred: offset + sentThisChunk,
              total: total,
              stopwatch: stopwatch,
              status: 'Передача...');
          return chunk;
        });
        await request.addStream(source);
      }
      if (control.cancelled) throw const HydraTransferCancelled();
      // A 12 MiB chunk can take a long time on a constrained uplink. The
      // socket is still interruptible; the transfer loop resumes from status.
      final response = await request.close().timeout(const Duration(hours: 2));
      final body = await utf8.decoder.bind(response).join();
      if (response.statusCode == HttpStatus.conflict) {
        final decoded = _decodeJsonMap(body);
        if (decoded['error'] == 'offset_mismatch' || decoded['error'] == 'upload_in_progress') {
          return decoded;
        }
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw _HttpStatusException(response.statusCode, 'Upload HTTP ${response.statusCode}: ${body.substring(0, body.length.clamp(0, 2000).toInt())}', uri: uri);
      }
      final decoded = _decodeJsonMap(body);
      if (decoded['ok'] != true && decoded['error'] != 'connection_interrupted') {
        throw HttpException('Upload rejected: ${decoded['error'] ?? body}', uri: uri);
      }
      return decoded;
    } on Object {
      request.abort(const SocketException('Upload request interrupted'));
      rethrow;
    } finally {
      control.request = null;
    }
  }

  Map<String, dynamic> _decodeJsonMap(String body) {
    final decoded = jsonDecode(body);
    if (decoded is! Map) throw const FormatException('Сервер вернул некорректный ответ передачи.');
    return Map<String, dynamic>.from(decoded);
  }

  /// Stream a local file in 12 MiB HTTP requests. Every retry asks the server
  /// for its current on-disk offset; a dropped request never causes duplicate
  /// bytes. No file contents are read into a whole-file byte array.
  Future<File> uploadFile(
    File file, {
    String? fileName,
    HydraTransferProgressCallback? onProgress,
    HydraTransferStatusCallback? onStatus,
  }) async {
    if (_baseUri == null || _token == null) throw StateError('Клиент не подключён.');
    final rawName = fileName ?? file.uri.pathSegments.last;
    _validateName(rawName);
    final name = rawName;
    final key = 'upload:$name';
    if (_activeTransfers.containsKey(key)) throw StateError('Этот файл уже передаётся.');
    final staleUploadId = _failedUploadIds[name];
    if (staleUploadId != null) {
      try {
        await _deleteFailedUpload(name, staleUploadId);
        _failedUploadIds.remove(name);
      } on Object catch (error) {
        throw StateError('Осталась незавершённая передача этого имени. Не удалось очистить её на хосте; проверь связь и повтори: $error');
      }
    }
    // Register the transfer before the first filesystem await so the Cancel
    // button is effective even while a mobile staging file is being inspected.
    final control = _TransferControl()..uploadId = _newUploadId();
    _activeTransfers[key] = control;
    final stopwatch = Stopwatch()..start();
    var acknowledged = 0;
    var total = 0;
    var consecutiveNetworkFailures = 0;
    try {
      if (!await file.exists()) throw FileSystemException('Файл не найден.', file.path);
      total = await file.length();
      while (true) {
        if (control.cancelled) throw const HydraTransferCancelled();
        onStatus?.call('Проверка точки продолжения на сервере...');
        try {
          final currentFileLength = await file.length();
          if (currentFileLength != total) {
            throw StateError('Исходный файл изменился во время передачи: было $total байт, стало $currentFileLength.');
          }
          final previousAcknowledged = acknowledged;
          final status = await _getUploadStatus(name, control.uploadId!, total);
          if (control.cancelled) throw const HydraTransferCancelled();
          if (status['complete'] == true) {
            acknowledged = total;
            _emitProgress(onProgress, direction: 'upload', name: name, transferred: total, total: total, stopwatch: stopwatch, status: 'Завершено');
            return file;
          }
          acknowledged = (status['uploadedBytes'] as num?)?.toInt() ?? 0;
          if (acknowledged < 0 || acknowledged > total) throw StateError('Сервер вернул недопустимое смещение $acknowledged.');
          if (acknowledged > previousAcknowledged) consecutiveNetworkFailures = 0;
          if (acknowledged == total) {
            // A process/server restart may leave a complete .part before the
            // final atomic rename. Send an empty final chunk to commit it.
            onStatus?.call('Завершение файла на сервере...');
            final commit = await _sendUploadChunk(file: file, name: name, uploadId: control.uploadId!, offset: total, total: total, chunkLength: 0, control: control, onProgress: onProgress, stopwatch: stopwatch);
            if (commit['error'] == 'upload_in_progress') {
              onStatus?.call('Сервер завершает предыдущий фрагмент, ожидание...');
              await Future<void>.delayed(retryDelay);
            } else {
              consecutiveNetworkFailures = 0;
            }
            continue;
          }
          final chunkLength = min(uploadChunkBytes, total - acknowledged).toInt();
          onStatus?.call('Передача...');
          final chunkResult = await _sendUploadChunk(
            file: file,
            name: name,
            uploadId: control.uploadId!,
            offset: acknowledged,
            total: total,
            chunkLength: chunkLength,
            control: control,
            onProgress: onProgress,
            stopwatch: stopwatch,
          );
          final durableBytes = (chunkResult['uploadedBytes'] as num?)?.toInt();
          if (durableBytes != null && durableBytes >= 0 && durableBytes <= total) {
            acknowledged = durableBytes;
            _emitProgress(
              onProgress,
              direction: 'upload',
              name: name,
              transferred: durableBytes,
              total: total,
              stopwatch: stopwatch,
              status: chunkResult['complete'] == true ? 'Завершено' : 'Подтверждено сервером',
            );
          }
          if (chunkResult['error'] == 'upload_in_progress') {
            onStatus?.call('Предыдущий фрагмент ещё записывается, ожидание...');
            await Future<void>.delayed(retryDelay);
          } else {
            consecutiveNetworkFailures = 0;
          }
        } on Object catch (error) {
          if (control.cancelled) throw const HydraTransferCancelled();
          if (!_isRetryable(error)) rethrow;
          consecutiveNetworkFailures++;
          if (consecutiveNetworkFailures >= maxConsecutiveUploadRetries) {
            throw SocketException('Сеть недоступна после $maxConsecutiveUploadRetries попыток. Передача остановлена; частичная копия будет удалена при доступности хоста. Последняя ошибка: $error');
          }
          onStatus?.call('Связь потеряна: попытка $consecutiveNetworkFailures/$maxConsecutiveUploadRetries. Повтор и докачка...');
          _emitProgress(onProgress, direction: 'upload', name: name, transferred: acknowledged, total: total, stopwatch: stopwatch, status: 'Ожидание сети');
          await Future<void>.delayed(retryDelay);
        }
      }
    } on Object {
      if (!control.cancelled && control.uploadId != null) {
        try {
          await _deleteFailedUpload(name, control.uploadId!);
          _failedUploadIds.remove(name);
        } on Object {
          // Keep the upload identity so a retry can clean the old .part before
          // creating a new uploadId for the same destination name.
          _failedUploadIds[name] = control.uploadId!;
        }
      }
      rethrow;
    } finally {
      if (identical(_activeTransfers[key], control)) _activeTransfers.remove(key);
      if (!control.finished.isCompleted) control.finished.complete();
    }
  }

  /// Backward-compatible path API; it delegates to the streaming uploader.
  Future<void> uploadPath(
    String path, {
    String? fileName,
    HydraTransferProgressCallback? onProgress,
    HydraTransferStatusCallback? onStatus,
  }) async {
    final file = File(path);
    await uploadFile(file, fileName: fileName, onProgress: onProgress, onStatus: onStatus);
  }

  /// Cancel an active upload/download. Upload cancellation removes only the
  /// matching server-side .part; download cancellation removes the local .part.
  Future<void> cancelTransfer(String key) async {
    final control = _activeTransfers[key];
    if (control == null) return;
    control.cancelled = true;
    control.request?.abort(const SocketException('Transfer cancelled by user'));
    try {
      await control.finished.future.timeout(const Duration(seconds: 8));
    } on TimeoutException {
      // The transfer loop will observe the cancellation flag on its next I/O.
    }
    if (key.startsWith('upload:') && control.uploadId != null) {
      final name = key.substring('upload:'.length);
      var removed = false;
      Object? lastError;
      for (var attempt = 0; attempt < 5; attempt++) {
        try {
          await _httpJson('DELETE', '/api/upload', query: {'name': name, 'uploadId': control.uploadId!});
          removed = true;
          break;
        } on HttpException catch (error) {
          if (!error.message.contains('upload_in_progress_try_again')) rethrow;
          lastError = error;
          await Future<void>.delayed(retryDelay);
        } on Object catch (error) {
          lastError = error;
          await Future<void>.delayed(retryDelay);
        }
      }
      if (!removed) {
        _failedUploadIds[name] = control.uploadId!;
        throw SocketException('Передача локально остановлена, но хост пока недоступен для удаления .part. Повтори отмену после восстановления связи. Последняя ошибка: $lastError');
      }
      _failedUploadIds.remove(name);
    }
    if (key.startsWith('download:') && control.partialPath != null) {
      final partial = File(control.partialPath!);
      if (await partial.exists()) await partial.delete();
    }
  }

  Future<File> downloadFile(
    String fileName,
    Directory destination, {
    int? expectedSize,
    HydraTransferProgressCallback? onProgress,
    HydraTransferStatusCallback? onStatus,
  }) async {
    if (_baseUri == null || _token == null) throw StateError('Клиент не подключён.');
    _validateName(fileName);
    final key = 'download:$fileName';
    if (_activeTransfers.containsKey(key)) throw StateError('Этот файл уже скачивается.');
    final partial = File('${destination.path}${Platform.pathSeparator}.$fileName.part');
    final target = File('${destination.path}${Platform.pathSeparator}$fileName');
    final control = _TransferControl()..partialPath = partial.path;
    _activeTransfers[key] = control;
    final stopwatch = Stopwatch()..start();
    var total = expectedSize ?? -1;
    try {
      await destination.create(recursive: true);
      if (await target.exists()) throw FileSystemException('Файл уже существует локально.', target.path);
      if (expectedSize == 0) {
        if (await partial.exists() && await partial.length() != 0) {
          throw StateError('Локальный частичный файл не совпадает с пустым файлом на сервере.');
        }
        if (!await partial.exists()) await partial.create(exclusive: true);
        if (control.cancelled) throw const HydraTransferCancelled();
        await partial.rename(target.path);
        _emitProgress(onProgress, direction: 'download', name: fileName, transferred: 0, total: 0, stopwatch: stopwatch, status: 'Завершено');
        return target;
      }
      while (true) {
        if (control.cancelled) throw const HydraTransferCancelled();
        final offset = await partial.exists() ? await partial.length() : 0;
        if (total >= 0 && offset > total) throw StateError('Локальный .part больше исходного файла.');
        if (total >= 0 && offset == total) {
          if (await target.exists()) throw FileSystemException('Файл появился локально во время скачивания.', target.path);
          await partial.rename(target.path);
          _emitProgress(onProgress, direction: 'download', name: fileName, transferred: total, total: total, stopwatch: stopwatch, status: 'Завершено');
          return target;
        }
        final uri = _apiUri('/api/download', {'name': fileName});
        try {
          onStatus?.call('Скачивание...');
          final request = await _http.getUrl(uri).timeout(const Duration(seconds: 20));
          control.request = request;
          request
            ..persistentConnection = true
            ..headers.set(HttpHeaders.authorizationHeader, 'Bearer ${_token!}')
            ..headers.set(HttpHeaders.acceptHeader, 'application/octet-stream');
          if (offset > 0) request.headers.set(HttpHeaders.rangeHeader, 'bytes=$offset-');
          final response = await request.close().timeout(const Duration(minutes: 5));
          if (offset > 0 && response.statusCode == HttpStatus.requestedRangeNotSatisfiable) {
            final rangeFailure = response.headers.value(HttpHeaders.contentRangeHeader) ?? '';
            final sizeMatch = RegExp(r'^bytes \*/(\d+)$').firstMatch(rangeFailure.trim());
            final serverSize = sizeMatch == null ? -1 : int.tryParse(sizeMatch.group(1)!);
            if (serverSize != null && serverSize == offset && (total < 0 || total == serverSize)) {
              total = serverSize;
              await response.drain<void>();
              if (await target.exists()) throw FileSystemException('Файл появился локально во время скачивания.', target.path);
              await partial.rename(target.path);
              _emitProgress(onProgress, direction: 'download', name: fileName, transferred: offset, total: serverSize, stopwatch: stopwatch, status: 'Завершено');
              return target;
            }
            final body = await utf8.decoder.bind(response).join();
            throw _HttpStatusException(HttpStatus.requestedRangeNotSatisfiable, 'Невозможно продолжить Range-загрузку: $rangeFailure $body', uri: uri);
          }
          if (offset == 0 && response.statusCode != HttpStatus.ok && response.statusCode != HttpStatus.partialContent) {
            final body = await utf8.decoder.bind(response).join();
            throw _HttpStatusException(response.statusCode, 'Download HTTP ${response.statusCode}: $body', uri: uri);
          }
          if (offset > 0 && response.statusCode != HttpStatus.partialContent) {
            final body = await utf8.decoder.bind(response).join();
            throw _HttpStatusException(response.statusCode, 'Сервер не поддержал Range для докачки (HTTP ${response.statusCode}): $body', uri: uri);
          }
          final contentRange = response.headers.value(HttpHeaders.contentRangeHeader);
          if (contentRange != null) {
            final match = RegExp(r'^bytes\s+(\d+)-(\d+)/(\d+)$').firstMatch(contentRange.trim());
            if (match == null || int.parse(match.group(1)!) != offset) {
              throw FormatException('Некорректный Content-Range: $contentRange');
            }
            total = int.parse(match.group(3)!);
          } else if (total < 0 && response.contentLength >= 0) {
            total = offset + response.contentLength;
          }
          if (expectedSize != null && total >= 0 && total != expectedSize) {
            throw StateError('Размер файла на сервере изменился: $total вместо $expectedSize.');
          }

          final raf = await partial.open(mode: FileMode.append);
          await raf.setPosition(offset);
          var receivedThisRequest = 0;
          try {
            await for (final incoming in response) {
              var cursor = 0;
              while (cursor < incoming.length) {
                final count = min(diskWriteChunkBytes, incoming.length - cursor).toInt();
                await raf.writeFrom(incoming, cursor, cursor + count);
                cursor += count;
                receivedThisRequest += count;
                final current = offset + receivedThisRequest;
                _emitProgress(onProgress, direction: 'download', name: fileName, transferred: current, total: total < 0 ? current : total, stopwatch: stopwatch, status: 'Скачивание...');
              }
            }
            await raf.flush();
          } finally {
            await raf.close();
          }
          control.request = null;
          if (response.contentLength >= 0 && receivedThisRequest != response.contentLength) {
            throw HttpException('Поток оборвался: ожидалось ${response.contentLength}, получено $receivedThisRequest байт.', uri: uri);
          }
          final currentLength = await partial.length();
          if (total >= 0 && currentLength > total) throw StateError('Размер локального файла превышает исходный.');
          if (total >= 0 && currentLength == total) {
            if (await target.exists()) throw FileSystemException('Файл появился локально во время скачивания.', target.path);
            await partial.rename(target.path);
            _emitProgress(onProgress, direction: 'download', name: fileName, transferred: total, total: total, stopwatch: stopwatch, status: 'Завершено');
            return target;
          }
          if (receivedThisRequest == 0) throw SocketException('Сервер не передал данные; повтор через 3 секунды.');
        } on Object catch (error) {
          control.request = null;
          if (control.cancelled) throw const HydraTransferCancelled();
          if (!_isRetryable(error)) rethrow;
          final current = await partial.exists() ? await partial.length() : 0;
          onStatus?.call('Связь потеряна, ожидание сети и докачка...');
          _emitProgress(onProgress, direction: 'download', name: fileName, transferred: current, total: total < 0 ? current : total, stopwatch: stopwatch, status: 'Ожидание сети');
          await Future<void>.delayed(retryDelay);
        }
      }
    } on HydraTransferCancelled {
      if (await partial.exists()) await partial.delete();
      rethrow;
    } finally {
      if (identical(_activeTransfers[key], control)) _activeTransfers.remove(key);
      if (!control.finished.isCompleted) control.finished.complete();
    }
  }

  static void _validateName(String name) {
    final windowsBaseName = name.split('.').first.toUpperCase();
    final windowsReserved = Platform.isWindows && (
      name.endsWith('.') || name.endsWith(' ') ||
      const <String>{'CON', 'PRN', 'AUX', 'NUL'}.contains(windowsBaseName) ||
      RegExp(r'^(COM|LPT)[1-9]$', caseSensitive: false).hasMatch(windowsBaseName)
    );
    if (name.isEmpty || name == '.' || name == '..' || name.contains('/') || name.contains('\\') ||
        name.contains(':') || name.contains(RegExp(r'[\x00-\x1F<>|?*"]')) ||
        name.startsWith('.') || name.endsWith('.part') || name.length > 180 || windowsReserved) {
      throw ArgumentError('Недопустимое имя файла.');
    }
  }

  void _failPending(Object error) {
    for (final completer in _pending.values) {
      if (!completer.isCompleted) completer.completeError(error);
    }
    _pending.clear();
  }

  Future<void> disconnect() async {
    for (final key in _activeTransfers.keys.toList()) {
      try {
        await cancelTransfer(key);
      } on Object {
        // Keep local/remote partial data if the host cannot be reached to
        // acknowledge DELETE; do not let an offline peer block disposal.
      }
    }
    await _socketSubscription?.cancel();
    _socketSubscription = null;
    final socket = _socket;
    _socket = null;
    if (socket != null) await socket.close(WebSocketStatus.goingAway, 'Client disconnected');
    _failPending(StateError('Соединение закрыто.'));
  }

  Future<void> dispose() async {
    if (_closed) return;
    _closed = true;
    await disconnect();
    await _socketMessageQueue;
    _http.close(force: true);
    await _events.close();
  }
}
