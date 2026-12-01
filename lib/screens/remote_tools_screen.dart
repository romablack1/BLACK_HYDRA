import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../services/host_platform_bridge.dart';
import '../services/remote_control_client.dart';
import '../widgets/keyboard_panel.dart';

class RemoteToolsScreen extends StatefulWidget {
  const RemoteToolsScreen({super.key});

  @override
  State<RemoteToolsScreen> createState() => _RemoteToolsScreenState();
}

class _RemoteToolsScreenState extends State<RemoteToolsScreen> {
  final TextEditingController _url = TextEditingController(text: 'http://127.0.0.1:8088');
  final TextEditingController _token = TextEditingController();
  final TextEditingController _clipboardText = TextEditingController();
  final TextEditingController _uploadPath = TextEditingController();
  final TextEditingController _terminalCommand = TextEditingController();
  final TextEditingController _terminalMasterPassword = TextEditingController();
  final List<String> _events = <String>[];
  final List<String> _terminalHistory = <String>[];
  final Set<String> _latchedModifiers = <String>{};
  HydraRemoteClient? _client;
  StreamSubscription<Map<String, dynamic>>? _eventSubscription;
  Map<String, dynamic> _telemetry = const {};
  List<Map<String, dynamic>> _files = const [];
  bool _hasFileMetadata = false;
  String? _filesHost;
  bool _connecting = false;
  bool _busy = false;
  bool _isUploading = false;
  bool _isLoadingFiles = false;
  Future<void>? _cacheLoadFuture;
  Future<bool>? _fileRefreshFuture;
  HydraRemoteClient? _fileRefreshOwner;
  final List<String> _pendingEvents = <String>[];
  final List<String> _pendingTerminalLines = <String>[];
  Map<String, dynamic>? _pendingTelemetry;
  Timer? _eventBatchTimer;
  int _frameGeneration = 0;
  final ValueNotifier<Uint8List?> _remoteScreenFrame = ValueNotifier<Uint8List?>(null);
  bool _connected = false;
  String? _activeTransferKey;
  String? _activeTransferName;
  String _transferStatus = '';
  HydraFileTransferProgress? _transferProgress;
  HydraFileTransferProgress? _pendingTransferProgress;
  Timer? _progressUiTimer;
  bool _trackpadEnabled = false; // false = Direct, true = Trackpad
  int _pointerCount = 0;
  final Map<int, Offset> _pointerDown = <int, Offset>{};
  final Map<int, Offset> _pointerLast = <int, Offset>{};
  bool _hadMultiPointer = false;
  bool _multiPointerMoved = false;
  double _maxPointerTravel = 0;
  double _pendingScrollDelta = 0;
  Timer? _scrollTimer;
  Timer? _trackpadMoveTimer;
  int _pendingMouseDx = 0;
  int _pendingMouseDy = 0;
  int _remoteScreenWidth = 0;
  int _remoteScreenHeight = 0;
  Timer? _directMoveTimer;
  Offset? _pendingDirectPoint;
  Size? _pendingDirectSurfaceSize;

  @override
  void initState() {
    super.initState();
    _isLoadingFiles = true;
    _cacheLoadFuture = _loadSavedHostUrl();
  }

  Future<void> _loadSavedHostUrl() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final file = File('${dir.path}/last_host_url.txt');
      if (await file.exists()) {
        final saved = (await file.readAsString()).trim();
        if (saved.isNotEmpty && mounted) setState(() => _url.text = saved);
      }
      await _loadCachedFiles();
    } catch (_) {
      await _loadCachedFiles();
    } finally {
      if (mounted) setState(() => _isLoadingFiles = false);
    }
  }

  String _hostOrigin(String value) {
    try {
      final parsed = Uri.parse(value.trim());
      if (!parsed.hasAuthority || parsed.host.isEmpty || !{'http', 'https'}.contains(parsed.scheme)) return '';
      return Uri(
        scheme: parsed.scheme,
        host: parsed.host,
        port: parsed.hasPort ? parsed.port : null,
      ).toString();
    } on FormatException {
      return '';
    }
  }

  Future<File> _filesCacheFile() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}/last_remote_files_cache.json');
  }

  Future<void> _loadCachedFiles() async {
    try {
      final file = await _filesCacheFile();
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map || decoded['host']?.toString() != _hostOrigin(_url.text)) return;
      final rawFiles = decoded['files'];
      if (rawFiles is List && mounted) {
        setState(() {
          _files = rawFiles.whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList(growable: false);
          _hasFileMetadata = true;
          _filesHost = decoded['host']?.toString();
        });
      }
    } on Object {
      // A stale or partially-written cache is ignored; the server remains source of truth.
    }
  }

  Future<void> _saveFilesCache(List<Map<String, dynamic>> files) async {
    try {
      final file = await _filesCacheFile();
      final host = _hostOrigin(_url.text);
      if (host.isEmpty) return;
      await file.writeAsString(jsonEncode(<String, Object?>{'host': host, 'files': files}), flush: true);
      _filesHost = host;
    } on Object {
      // Caching metadata is best effort; file transfer itself is unaffected.
    }
  }

  Future<void> _saveHostUrl(String url) async {
    try {
      final origin = _hostOrigin(url);
      if (origin.isEmpty) return;
      // Persist only the node origin. Query, fragment, user-info and any
      // accidental inline credentials must never become part of this setting.
      final dir = await getApplicationSupportDirectory();
      await File('${dir.path}/last_host_url.txt').writeAsString(origin, flush: true);
    } catch (_) {}
  }

  @override
  void dispose() {
    _trackpadMoveTimer?.cancel();
    _scrollTimer?.cancel();
    _directMoveTimer?.cancel();
    _progressUiTimer?.cancel();
    _eventBatchTimer?.cancel();
    _eventSubscription?.cancel();
    _isUploading = false;
    _isLoadingFiles = false;
    _frameGeneration++;
    _remoteScreenFrame.dispose();
    // HydraRemoteClient.dispose() owns the one cancellation path for every
    // active transfer and keeps its HTTP client alive until DELETE is attempted.
    final client = _client;
    if (client != null) unawaited(client.dispose());
    _url.dispose();
    _token.dispose();
    _clipboardText.dispose();
    _uploadPath.dispose();
    _terminalCommand.dispose();
    _terminalMasterPassword.dispose();
    unawaited(HostPlatformBridge.setKeepScreenOn(false));
    super.dispose();
  }

  Future<void> _connect() async {
    final url = _url.text.trim();
    final token = _token.text.trim();
    if (url.isEmpty || token.isEmpty) {
      _toast('Введи адрес узла и секретный токен.');
      return;
    }
    if (_filesHost != null && _filesHost != _hostOrigin(url)) {
      setState(() {
        _files = const [];
        _hasFileMetadata = false;
        _isLoadingFiles = true;
      });
    }
    await _saveHostUrl(url); // Persist the host address only; the secret token is never written.
    setState(() {
      _connecting = true;
      _connected = false;
      _remoteScreenWidth = 0;
      _remoteScreenHeight = 0;
      _remoteScreenFrame.value = null;
    });
    await _eventSubscription?.cancel();
    await _client?.dispose();
    _client = null;
    final client = HydraRemoteClient();
    try {
      await client.connect(serverUrl: url, token: token);
      _client = client;
      await HostPlatformBridge.setKeepScreenOn(true);
      _eventSubscription = client.events.listen(_onServerEvent);
      if (mounted) {
        setState(() {
          _connected = true;
          _connectionExpanded = false;
          _events.insert(0, 'Подключение установлено: $url');
        });
      }
      await _refreshFiles(silent: true);
      _toast('BLACK HYDRA подключена.');
    } on Object catch (error) {
      await client.dispose();
      if (mounted) {
        setState(() {
          _connected = false;
          _events.insert(0, 'Ошибка подключения: $error');
        });
      }
      _toast('Не удалось подключиться: $error');
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  Future<void> _disconnect() async {
    final client = _client;
    for (final modifier in _latchedModifiers.toList()) {
      try {
        await client?.sendKey(_remoteKeyAlias(modifier), false);
      } on Object {
        // The socket may already have been dropped by the peer.
      }
    }
    _latchedModifiers.clear();
    _remoteScreenWidth = 0;
    _remoteScreenHeight = 0;
    _remoteScreenFrame.value = null;
    _pointerDown.clear();
    _pointerLast.clear();
    _pointerCount = 0;
    _maxPointerTravel = 0;
    _pendingScrollDelta = 0;
    _scrollTimer?.cancel();
    _scrollTimer = null;
    _directMoveTimer?.cancel();
    _directMoveTimer = null;
    _pendingDirectPoint = null;
    _pendingDirectSurfaceSize = null;
    _pendingMouseDx = 0;
    _pendingMouseDy = 0;
    _trackpadMoveTimer?.cancel();
    _trackpadMoveTimer = null;
    await _eventSubscription?.cancel();
    _eventSubscription = null;
    await client?.dispose();
    await HostPlatformBridge.setKeepScreenOn(false);
    _client = null;
    if (mounted) setState(() { _connected = false; _telemetry = const {}; });
    _toast('Соединение закрыто.');
  }

  String _remoteKeyAlias(String key) => switch (key) {
        'Caps' => 'CapsLock',
        'Ctrl' => 'Ctrl',
        'Win' => 'Win',
        'Num' => 'NumLock',
        'Del' => 'Delete',
        '↵' => 'Enter',
        'PrtSc' => 'PrintScreen',
        'Ins' => 'Insert',
        'PgUp' => 'PageUp',
        'PgDn' => 'PageDown',
        '⌫' => 'Backspace',
        '↑' => 'ArrowUp',
        '↓' => 'ArrowDown',
        '←' => 'ArrowLeft',
        '→' => 'ArrowRight',
        _ => key,
      };

  void _queueUiFlush() {
    if (_eventBatchTimer?.isActive == true) return;
    _eventBatchTimer = Timer(const Duration(milliseconds: 120), _flushPendingUi);
  }

  void _flushPendingUi() {
    _eventBatchTimer = null;
    if (!mounted) return;
    if (_pendingEvents.isEmpty && _pendingTerminalLines.isEmpty && _pendingTelemetry == null) return;
    setState(() {
      if (_pendingTelemetry != null) {
        _telemetry = _pendingTelemetry!;
        _pendingTelemetry = null;
      }
      if (_pendingTerminalLines.isNotEmpty) {
        _terminalHistory.addAll(_pendingTerminalLines);
        _pendingTerminalLines.clear();
        if (_terminalHistory.length > 500) _terminalHistory.removeRange(0, _terminalHistory.length - 500);
      }
      if (_pendingEvents.isNotEmpty) {
        _events.insertAll(0, _pendingEvents.reversed);
        _pendingEvents.clear();
        if (_events.length > 80) _events.removeRange(80, _events.length);
      }
    });
  }

  void _onServerEvent(Map<String, dynamic> event) {
    if (!mounted) return;
    final type = event['type']?.toString() ?? 'event';
    if (type == 'telemetry') {
      _pendingTelemetry = event;
      _queueUiFlush();
      return;
    }
    if (type == 'frame') {
      final generation = ++_frameGeneration;
      final bytes = event['bytes'];
      if (bytes is Uint8List) {
        // Both the compact preview and the pushed fullscreen route listen to
        // one notifier, so the latter never freezes on its initial frame.
        if (!mounted || generation != _frameGeneration) return;
        _remoteScreenWidth = (event['width'] as num?)?.toInt() ?? _remoteScreenWidth;
        _remoteScreenHeight = (event['height'] as num?)?.toInt() ?? _remoteScreenHeight;
        _remoteScreenFrame.value = bytes;
        return;
      }
      // Compatibility fallback for older hosts that still send base64-only frames.
      final b64 = event['data']?.toString();
      if (b64 == null || b64.isEmpty) return;
      unawaited(() async {
        try {
          final decoded = await Isolate.run<Uint8List>(() => base64Decode(b64));
          if (!mounted || generation != _frameGeneration) return;
          _remoteScreenWidth = (event['width'] as num?)?.toInt() ?? _remoteScreenWidth;
          _remoteScreenHeight = (event['height'] as num?)?.toInt() ?? _remoteScreenHeight;
          _remoteScreenFrame.value = decoded;
        } on Object catch (error) {
          if (mounted) {
            _pendingEvents.add('Ошибка декодирования кадра: $error');
            _queueUiFlush();
          }
        }
      }());
      return;
    }
    final message = event['message']?.toString();
    if (type == 'terminal_output') {
      final stream = event['stream']?.toString() ?? 'stdout';
      final text = event['text']?.toString() ?? '';
      if (text.isNotEmpty) {
        _pendingTerminalLines.add('[$stream] $text');
        if (_pendingTerminalLines.length > 100) _pendingTerminalLines.removeRange(0, _pendingTerminalLines.length - 100);
        _queueUiFlush();
      }
      return;
    }
    if (type == 'terminal_complete') {
      _pendingTerminalLines.add('[system] ${event['message']?.toString() ?? 'Терминальная команда завершена.'}');
      _queueUiFlush();
      return;
    }
    final line = message == null || message.isEmpty ? type : '$type: $message';
    _pendingEvents.add('${DateTime.now().toLocal().toString().substring(11, 19)}  $line');
    if (_pendingEvents.length > 80) _pendingEvents.removeRange(0, _pendingEvents.length - 80);
    if (type == 'connection_closed' || type == 'connection_error') {
      _connected = false;
      _remoteScreenWidth = 0;
      _remoteScreenHeight = 0;
      _remoteScreenFrame.value = null;
    }
    _queueUiFlush();
  }

  Future<void> _runMacro(String action, String label) async {
    final client = _client;
    if (client == null) return _toast('Сначала подключись к хосту.');
    setState(() => _busy = true);
    try {
      final result = await client.runMacro(action);
      _toast(result['message']?.toString() ?? (result['ok'] == true ? '$label выполнено.' : '$label не выполнено.'));
    } on Object catch (error) {
      _toast('$label: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendClipboard() async {
    final client = _client;
    if (client == null) return _toast('Сначала подключись к хосту.');
    try {
      await client.setRemoteClipboard(_clipboardText.text);
      _toast('Текст отправлен в буфер обмена хоста.');
    } on Object catch (error) {
      _toast('Ошибка отправки буфера: $error');
    }
  }

  Future<void> _readClipboard() async {
    final client = _client;
    if (client == null) return _toast('Сначала подключись к хосту.');
    try {
      final text = await client.getRemoteClipboard();
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) setState(() => _clipboardText.text = text);
      _toast('Буфер хоста скопирован на это устройство.');
    } on Object catch (error) {
      _toast('Ошибка чтения буфера: $error');
    }
  }

  Future<bool> _refreshFiles({bool silent = false}) async {
    final client = _client;
    if (client == null) return false;
    final pendingRefresh = _fileRefreshFuture;
    if (pendingRefresh != null && identical(_fileRefreshOwner, client)) {
      return pendingRefresh;
    }
    if (pendingRefresh != null) await pendingRefresh;
    if (!mounted || !identical(client, _client)) return false;

    late final Future<bool> refresh;
    refresh = () async {
      // Do not race the startup URL/cache read: the cache is only a placeholder,
      // and the live server list must always become the authoritative state.
      await _cacheLoadFuture;
      if (!mounted || !identical(client, _client)) return false;
      setState(() => _isLoadingFiles = true);
      var loaded = false;
      try {
        final files = await client.listFiles();
        if (mounted && identical(client, _client)) {
          setState(() {
            _files = files;
            _hasFileMetadata = true;
            _filesHost = _hostOrigin(_url.text);
          });
          loaded = true;
          await _saveFilesCache(files);
        }
      } on Object catch (error) {
        if (!silent && mounted) _toast('Не удалось получить список файлов: $error');
      } finally {
        if (mounted) setState(() => _isLoadingFiles = false);
      }
      return loaded;
    }();
    _fileRefreshOwner = client;
    _fileRefreshFuture = refresh;
    try {
      return await refresh;
    } finally {
      if (identical(_fileRefreshFuture, refresh)) {
        _fileRefreshFuture = null;
        _fileRefreshOwner = null;
      }
    }
  }

  void _updateTransferProgress(HydraFileTransferProgress progress) {
    if (!mounted) return;
    _pendingTransferProgress = progress;
    // File streams can produce hundreds of thousands of 64 KiB events for a
    // multi-gigabyte transfer. Rebuild the UI at most four times per second.
    if (_progressUiTimer?.isActive == true) return;
    _progressUiTimer = Timer(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      final latest = _pendingTransferProgress;
      if (latest != null) setState(() => _transferProgress = latest);
      _pendingTransferProgress = null;
    });
  }

  void _updateTransferStatus(String status) {
    if (!mounted || status == _transferStatus) return;
    setState(() => _transferStatus = status);
  }

  String _formatTransferBytes(int bytes) {
    const units = <String>['Б', 'КиБ', 'МиБ', 'ГиБ', 'ТиБ'];
    var value = bytes.toDouble();
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    return '${value.toStringAsFixed(unit == 0 ? 0 : 2)} ${units[unit]}';
  }

  Future<void> _uploadFile() async {
    final client = _client;
    if (client == null) return _toast('Сначала подключись к хосту.');
    if (_isUploading || _busy) return;
    if (mounted) setState(() => _isUploading = true);
    late String localPath;
    String? uploadName;
    int? pickerReportedSize;
    var pickedMobileFile = false;
    var pickedFileCanBeCleared = false;
    try {
      if (Platform.isAndroid || Platform.isIOS) {
        final picked = await HostPlatformBridge.pickUploadFile();
        if (picked == null) return;
        localPath = picked.path;
        uploadName = picked.name;
        pickerReportedSize = picked.size;
        pickedMobileFile = true;
        // The original document remains in SAF/iCloud Files; the private
        // staging copy is disposable after success, cancellation or error.
        pickedFileCanBeCleared = true;
        if (!mounted || !identical(client, _client)) return;
      } else {
        localPath = _uploadPath.text.trim();
        if (localPath.isEmpty) return _toast('Укажи путь к файлу на этом компьютере.');
      }
      final file = File(localPath);
      if (!await file.exists()) throw FileSystemException('Файл не найден.', localPath);
      final uploadLength = await file.length();
      if (pickerReportedSize != null && pickerReportedSize != uploadLength) {
        throw FileSystemException('Размер подготовленного файла не совпадает с размером из Android DocumentProvider ($pickerReportedSize != $uploadLength). Повтори выбор файла.', localPath);
      }
      final name = uploadName ?? (file.uri.pathSegments.isEmpty ? localPath.split(Platform.pathSeparator).last : file.uri.pathSegments.last);
      if (!mounted) return;
      setState(() {
        _busy = true;
        _isUploading = true;
        _activeTransferKey = 'upload:$name';
        _activeTransferName = name;
        _transferStatus = 'Подготовка потоковой загрузки...';
        _transferProgress = HydraFileTransferProgress(direction: 'upload', fileName: name, transferredBytes: 0, totalBytes: uploadLength, bytesPerSecond: 0, status: _transferStatus);
      });
      await client.uploadPath(
        localPath,
        fileName: uploadName,
        onProgress: _updateTransferProgress,
        onStatus: _updateTransferStatus,
      );
      // The native Android/iOS document picker stages a selected file on disk.
      // Clear the private staging copy in finally for every outcome. The
      // original document remains available in the platform document provider.
      final filesRefreshed = await _refreshFiles(silent: true);
      if (filesRefreshed) {
        _toast('Файл успешно передан: $name');
      } else {
        _toast('Файл передан, но список файлов не обновился. Нажми «Обновить».');
      }
    } on HydraTransferCancelled {
      pickedFileCanBeCleared = true;
      _toast('Передача остановлена; запрос на удаление незавершённой копии отправляется отдельно.');
    } on Object catch (error) {
      _toast('Ошибка загрузки файла: $error');
    } finally {
      if (pickedMobileFile && pickedFileCanBeCleared) {
        try {
          await HostPlatformBridge.clearPickedFileTemp();
        } on Object {
          // Best-effort cleanup; a failed transfer's partial copy is not the host-side .part.
        }
      }
      if (mounted) {
        setState(() {
          _isUploading = false;
          _busy = false;
          _activeTransferKey = null;
          _activeTransferName = null;
        });
      }
    }
  }

  Future<Directory> _localDownloadDirectory() async {
    if (Platform.isAndroid || Platform.isIOS) return Directory(await HostPlatformBridge.downloadsDirectory());
    final home = Platform.isWindows
        ? (Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? Directory.current.path)
        : (Platform.environment['HOME'] ?? Directory.current.path);
    return Directory('$home${Platform.pathSeparator}Downloads${Platform.pathSeparator}BlackHydra_Drop');
  }

  Future<void> _downloadFile(String name, int expectedSize) async {
    final client = _client;
    if (client == null) return;
    setState(() {
      _busy = true;
      _activeTransferKey = 'download:$name';
      _activeTransferName = name;
      _transferStatus = 'Подготовка докачки...';
      _transferProgress = HydraFileTransferProgress(direction: 'download', fileName: name, transferredBytes: 0, totalBytes: expectedSize, bytesPerSecond: 0, status: _transferStatus);
    });
    try {
      final destination = await _localDownloadDirectory();
      final file = await client.downloadFile(
        name,
        destination,
        expectedSize: expectedSize,
        onProgress: _updateTransferProgress,
        onStatus: _updateTransferStatus,
      );
      _toast('Скачано: ${file.path}');
    } on HydraTransferCancelled {
      _toast('Скачивание остановлено; локальная частичная копия удалена.');
    } on Object catch (error) {
      _toast('Ошибка скачивания файла: $error');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _activeTransferKey = null;
          _activeTransferName = null;
        });
      }
    }
  }

  Future<void> _cancelActiveTransfer() async {
    final client = _client;
    final key = _activeTransferKey;
    if (client == null || key == null) return;
    if (mounted) setState(() => _transferStatus = 'Отмена и удаление незавершённого файла...');
    try {
      await client.cancelTransfer(key);
      _toast(key.startsWith('upload:')
          ? 'Незавершённая копия на хосте удалена.'
          : 'Локальная незавершённая копия удалена.');
    } on Object catch (error) {
      _toast('Локальная передача остановлена, но удаление на хосте не подтверждено: $error');
    }
  }

  Future<void> _adaptScreenToPhone() async {
    final client = _client;
    if (client == null) return _toast('Сначала подключись к хосту.');
    final media = MediaQuery.of(context);
    final dpr = media.devicePixelRatio;
    final width = (media.size.width * dpr).round();
    final height = (media.size.height * dpr).round();
    final orientation = media.orientation == Orientation.portrait ? 'portrait' : 'landscape';
    setState(() => _busy = true);
    try {
      final result = await client.applyPhoneResolution(width: width, height: height, orientation: orientation);
      _toast(result['message']?.toString() ?? 'Разрешение применено.');
    } on Object catch (error) {
      _toast('Не удалось подогнать разрешение: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restoreScreenResolution() async {
    final client = _client;
    if (client == null) return _toast('Сначала подключись к хосту.');
    setState(() => _busy = true);
    try {
      final result = await client.restoreOriginalResolution();
      _toast(result['message']?.toString() ?? 'Исходное разрешение восстановлено.');
    } on Object catch (error) {
      _toast('Не удалось восстановить разрешение: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runTerminalCommand() async {
    final client = _client;
    if (client == null) return _toast('Сначала подключись к хосту.');
    final command = _terminalCommand.text.trim();
    final password = _terminalMasterPassword.text;
    if (command.isEmpty) return _toast('Введи команду.');
    if (password.length < 14) return _toast('Введи мастер-пароль терминала (минимум 14 символов).');
    setState(() {
      _busy = true;
      _terminalHistory.add('> $command');
    });
    try {
      await client.runTerminal(command: command, masterPassword: password);
      if (mounted) _terminalCommand.clear();
    } on Object catch (error) {
      if (mounted) setState(() => _terminalHistory.add('[error] $error'));
      _toast('Терминал: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendKeyboardText(String text) async {
    final client = _client;
    if (text.isEmpty || client == null) return;
    final modifiers = _latchedModifiers.toList(growable: false);
    try {
      if (modifiers.isEmpty) {
        final result = await client.sendText(text);
        _toast(result['message']?.toString() ?? 'Текст отправлен.');
        return;
      }

      // Native IMEs often return a whole input string. With Ctrl/Alt latched,
      // the first ASCII character is the next key press (the combo target); the
      // remaining text follows after modifiers are released.
      final first = String.fromCharCodes(text.runes.take(1));
      if (first.length != 1 || !RegExp(r'^[a-zA-Z0-9]$').hasMatch(first)) {
        throw StateError('Для сочетания Ctrl/Alt введи одну латинскую букву или цифру.');
      }
      var pressed = false;
      try {
        await client.sendKey(first, true);
        pressed = true;
        await client.sendKey(first, false);
        pressed = false;
      } finally {
        if (pressed) {
          try { await client.sendKey(first, false); } on Object { /* best effort */ }
        }
        for (final modifier in modifiers.reversed) {
          try { await client.sendKey(_remoteKeyAlias(modifier), false); } on Object { /* best effort */ }
        }
        _latchedModifiers.clear();
        if (mounted) setState(() {});
      }
      final remaining = String.fromCharCodes(text.runes.skip(1));
      if (remaining.isNotEmpty) {
        final result = await client.sendText(remaining);
        _toast(result['message']?.toString() ?? 'Сочетание и текст отправлены.');
      } else {
        _toast('Сочетание отправлено.');
      }
    } on Object catch (error) {
      _toast('Ошибка отправки текста: $error');
    }
  }

  String _remoteKeyName(VirtualKey key) => key.code.startsWith('Numpad') ? key.code : _remoteKeyAlias(key.label);

  Future<void> _applyVirtualKey(VirtualKey key) async {
    final client = _client;
    if (client == null) return;
    if (key.modifier) {
      final down = !_latchedModifiers.contains(key.label);
      try {
        await client.sendKey(_remoteKeyName(key), down);
        if (down) {
          _latchedModifiers.add(key.label);
        } else {
          _latchedModifiers.remove(key.label);
        }
        if (mounted) setState(() {});
      } on Object catch (error) {
        // Keep the visual latch state consistent with the last acknowledged key state.
        _toast('Ошибка модификатора ${key.label}: $error');
      }
      return;
    }

    final modifiers = _latchedModifiers.toList(growable: false);
    final symbol = key.label;
    if (const <String>{'~', '|', r'\', '`'}.contains(symbol) && modifiers.isEmpty) {
      await _sendKeyboardText(symbol);
      return;
    }
    final shiftedSymbol = symbol == '~' || symbol == '|';
    final keyName = switch (symbol) {
      '~' || '`' => '`',
      '|' || r'\' => r'\',
      _ => _remoteKeyName(key),
    };
    var extraShiftDown = false;
    var keyDownAcknowledged = false;
    try {
      if (shiftedSymbol && !modifiers.contains('Shift')) {
        await client.sendKey('Shift', true);
        extraShiftDown = true;
      }
      // Modifier key-down events were sent when the user latched them. Re-send
      // only the target key, then release the latched modifiers in finally.
      await client.sendKey(keyName, true);
      keyDownAcknowledged = true;
      await client.sendKey(keyName, false);
      keyDownAcknowledged = false;
    } on Object catch (error) {
      _toast('Ошибка ввода клавиши: $error');
    } finally {
      if (keyDownAcknowledged) {
        try {
          await client.sendKey(keyName, false);
        } on Object {
          // Connection may have closed; host releases the virtual device on disconnect.
        }
      }
      if (extraShiftDown) {
        try { await client.sendKey('Shift', false); } on Object { /* best effort */ }
      }
      for (final modifier in modifiers.reversed) {
        try {
          await client.sendKey(_remoteKeyAlias(modifier), false);
        } on Object {
          // Best-effort release avoids leaving modifiers latched after a network error.
        }
      }
      _latchedModifiers.clear();
      if (mounted) setState(() {});
    }
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  void _onPointerDown(PointerDownEvent event) {
    if (!_connected) return;
    if (_pointerDown.isEmpty) {
      _maxPointerTravel = 0;
      _hadMultiPointer = false;
      _multiPointerMoved = false;
    }
    _pointerDown[event.pointer] = event.localPosition;
    _pointerLast[event.pointer] = event.localPosition;
    _pointerCount = _pointerDown.length;
    if (_pointerCount >= 2) {
      _hadMultiPointer = true;
      _multiPointerMoved = false;
      _maxPointerTravel = 0;
      // A pending one-finger absolute move must not leak into a two-finger
      // scroll gesture after the second finger touches the screen.
      _directMoveTimer?.cancel();
      _directMoveTimer = null;
      _pendingDirectPoint = null;
      _pendingDirectSurfaceSize = null;
    }
  }

  Offset _mapSurfaceToDesktop(Offset localPosition, Size surfaceSize) {
    final sourceWidth = _remoteScreenWidth > 0 ? _remoteScreenWidth.toDouble() : surfaceSize.width;
    final sourceHeight = _remoteScreenHeight > 0 ? _remoteScreenHeight.toDouble() : surfaceSize.height;
    final imageAspect = sourceWidth / sourceHeight;
    final surfaceAspect = surfaceSize.width / surfaceSize.height;
    late double renderedWidth;
    late double renderedHeight;
    late double offsetX;
    late double offsetY;
    if (surfaceAspect > imageAspect) {
      renderedHeight = surfaceSize.height;
      renderedWidth = renderedHeight * imageAspect;
      offsetX = (surfaceSize.width - renderedWidth) / 2;
      offsetY = 0;
    } else {
      renderedWidth = surfaceSize.width;
      renderedHeight = renderedWidth / imageAspect;
      offsetX = 0;
      offsetY = (surfaceSize.height - renderedHeight) / 2;
    }
    final normalizedX = ((localPosition.dx - offsetX) / renderedWidth).clamp(0.0, 1.0);
    final normalizedY = ((localPosition.dy - offsetY) / renderedHeight).clamp(0.0, 1.0);
    return Offset(
      (normalizedX * (sourceWidth - 1)).roundToDouble(),
      (normalizedY * (sourceHeight - 1)).roundToDouble(),
    );
  }

  void _queueDirectMove(Offset localPosition, Size surfaceSize) {
    _pendingDirectPoint = localPosition;
    _pendingDirectSurfaceSize = surfaceSize;
    if (_directMoveTimer?.isActive == true) return;
    // Coalesce pointer events into ~30 Hz absolute cursor updates. The latest
    // point wins, so a slow ydotool process never accumulates stale positions.
    _directMoveTimer = Timer(const Duration(milliseconds: 33), _flushDirectMove);
  }

  void _flushDirectMove() {
    _directMoveTimer?.cancel();
    _directMoveTimer = null;
    final point = _pendingDirectPoint;
    final size = _pendingDirectSurfaceSize;
    _pendingDirectPoint = null;
    _pendingDirectSurfaceSize = null;
    if (point == null || size == null || !_connected || _trackpadEnabled) return;
    final remote = _mapSurfaceToDesktop(point, size);
    _sendTrackpadMessage(<String, Object?>{
      'type': 'mouse_move_absolute',
      'x': remote.dx.round(),
      'y': remote.dy.round(),
    });
  }

  void _queueScroll(double deltaY) {
    if (deltaY.abs() < 0.1) return;
    _pendingScrollDelta = (_pendingScrollDelta + deltaY).clamp(-1600.0, 1600.0).toDouble();
    if (_scrollTimer?.isActive == true) return;
    _scrollTimer = Timer(const Duration(milliseconds: 33), () {
      _scrollTimer = null;
      final delta = _pendingScrollDelta;
      _pendingScrollDelta = 0;
      final scroll = (-delta * 1.5).round();
      if (scroll != 0) _sendTrackpadMessage(<String, Object?>{'type': 'mouse_scroll', 'deltaY': scroll});
    });
  }

  void _onPointerMove(PointerMoveEvent event, Size surfaceSize) {
    if (!_connected) return;
    final previous = _pointerLast[event.pointer];
    if (previous == null) return;
    final delta = event.localPosition - previous;
    _pointerLast[event.pointer] = event.localPosition;
    if (delta.distanceSquared > 0) {
      _maxPointerTravel = max(_maxPointerTravel, (event.localPosition - (_pointerDown[event.pointer] ?? event.localPosition)).distance).toDouble();
    }

    final pointerCount = _pointerDown.length;
    if (pointerCount == 1) {
      // Once a gesture became multi-touch, keep it classified as a scroll/right-
      // click gesture until every finger is lifted. The remaining finger must
      // not suddenly switch back to absolute Direct cursor movement.
      if (_hadMultiPointer) return;
      if (_trackpadEnabled) {
        _queueTrackpadMove((delta.dx * 2.2).round(), (delta.dy * 2.2).round());
      } else {
        _queueDirectMove(event.localPosition, surfaceSize);
      }
      return;
    }
    if (pointerCount >= 2 && delta.distanceSquared >= 1.0) {
      _multiPointerMoved = true;
      // Listener receives each finger separately; divide by pointer count so
      // the accumulated delta approximates the two-finger centroid movement.
      _queueScroll(delta.dy / pointerCount);
    }
  }

  void _sendTrackpadMessage(Map<String, Object?> message) {
    final client = _client;
    if (client == null || !_connected) return;
    unawaited(client.send(message).catchError((Object error) {
      if (mounted) _toast('Управление мышью: $error');
    }));
  }

  void _sendTrackpadClick(String button) {
    final client = _client;
    if (client == null || !_connected) return;
    unawaited(client.clickMouse(button).then<void>((_) {}).catchError((Object error) {
      if (mounted) _toast('Клик мыши: $error');
    }));
  }

  void _queueTrackpadMove(int dx, int dy) {
    if (dx == 0 && dy == 0) return;
    _pendingMouseDx = (_pendingMouseDx + dx).clamp(-2000, 2000).toInt();
    _pendingMouseDy = (_pendingMouseDy + dy).clamp(-2000, 2000).toInt();
    if (_trackpadMoveTimer?.isActive == true) return;
    _trackpadMoveTimer = Timer(const Duration(milliseconds: 33), () {
      final pendingDx = _pendingMouseDx;
      final pendingDy = _pendingMouseDy;
      _pendingMouseDx = 0;
      _pendingMouseDy = 0;
      _trackpadMoveTimer = null;
      _sendTrackpadMessage(<String, Object?>{'type': 'mouse_move', 'dx': pendingDx, 'dy': pendingDy});
    });
  }

  void _onPointerUp(PointerEvent event, Size surfaceSize) {
    if (!_connected) {
      _pointerDown.remove(event.pointer);
      _pointerLast.remove(event.pointer);
      _pointerCount = _pointerDown.length;
      return;
    }
    final before = _pointerDown.length;
    final start = _pointerDown[event.pointer] ?? event.localPosition;
    _maxPointerTravel = max(_maxPointerTravel, (event.localPosition - start).distance).toDouble();
    _pointerDown.remove(event.pointer);
    _pointerLast.remove(event.pointer);
    _pointerCount = _pointerDown.length;

    if (before == 1 && !_hadMultiPointer && _maxPointerTravel < 10) {
      if (_trackpadEnabled) {
        _sendTrackpadClick('left');
      } else {
        final remote = _mapSurfaceToDesktop(event.localPosition, surfaceSize);
        _sendDirectClick(remote, 'left');
      }
    } else if (before == 1 && !_hadMultiPointer) {
      _flushDirectMove();
    }

    if (_pointerCount == 0) {
      if (_hadMultiPointer && !_multiPointerMoved && _maxPointerTravel < 14) {
        if (_trackpadEnabled) {
          _sendTrackpadClick('right');
        } else {
          final remote = _mapSurfaceToDesktop(event.localPosition, surfaceSize);
          _sendDirectClick(remote, 'right');
        }
      } else if (!_trackpadEnabled) {
        _flushDirectMove();
      }
      _hadMultiPointer = false;
      _multiPointerMoved = false;
      _maxPointerTravel = 0;
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    _pointerDown.remove(event.pointer);
    _pointerLast.remove(event.pointer);
    _pointerCount = _pointerDown.length;
    if (_pointerCount == 0) {
      _hadMultiPointer = false;
      _multiPointerMoved = false;
      _maxPointerTravel = 0;
      _directMoveTimer?.cancel();
      _directMoveTimer = null;
      _pendingDirectPoint = null;
      _pendingDirectSurfaceSize = null;
      _scrollTimer?.cancel();
      _scrollTimer = null;
      _pendingScrollDelta = 0;
    }
  }

  void _sendDirectClick(Offset remote, String button) {
    _directMoveTimer?.cancel();
    _directMoveTimer = null;
    _pendingDirectPoint = null;
    _pendingDirectSurfaceSize = null;
    final client = _client;
    if (client == null || !_connected) return;
    unawaited(() async {
      try {
        await client.send(<String, Object?>{
          'type': 'mouse_move_absolute',
          'x': remote.dx.round(),
          'y': remote.dy.round(),
        });
        await client.clickMouse(button);
      } on Object catch (error) {
        if (mounted) _toast('Direct click: $error');
      }
    }());
  }

  bool _connectionExpanded = true;
  Widget _connectionCard() {
    final compact = _connected && !_connectionExpanded;
    final cpu = (_telemetry['cpuPercent'] as num?)?.toStringAsFixed(0) ?? '—';
    final temperature = (_telemetry['cpuTemperatureC'] as num?)?.toStringAsFixed(0) ?? '—';
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: compact ? 9 : 14, vertical: compact ? 6 : 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            const Icon(Icons.hub_outlined, color: Color(0xFFCA9AFF), size: 20),
            const SizedBox(width: 7),
            Expanded(
              child: InkWell(
                onTap: () => setState(() => _connectionExpanded = !_connectionExpanded),
                child: Text(
                  _connected ? (_telemetry['hostName']?.toString() ?? 'BLACK HYDRA') : 'Подключение к узлу',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                ),
              ),
            ),
            if (compact) ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                decoration: BoxDecoration(color: Colors.green.withValues(alpha: .14), borderRadius: BorderRadius.circular(20)),
                child: const Text('ONLINE', style: TextStyle(color: Colors.greenAccent, fontSize: 8, fontWeight: FontWeight.w900)),
              ),
              const SizedBox(width: 5),
              Flexible(child: Text('CPU $cpu% · $temperature°', style: const TextStyle(fontSize: 9, color: Colors.white70), maxLines: 1, overflow: TextOverflow.ellipsis)),
              const SizedBox(width: 3),
              IconButton(
                icon: const Icon(Icons.link_off, size: 17, color: Colors.redAccent),
                tooltip: 'Отключиться',
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                padding: EdgeInsets.zero,
                onPressed: _disconnect,
              ),
            ] else ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(color: (_connected ? Colors.green : Colors.grey).withValues(alpha: .14), borderRadius: BorderRadius.circular(20)),
                child: Text(_connected ? 'ONLINE' : 'OFFLINE', style: TextStyle(color: _connected ? Colors.greenAccent : Colors.white54, fontSize: 9, fontWeight: FontWeight.w800)),
              ),
            ],
            IconButton(
              onPressed: () => setState(() => _connectionExpanded = !_connectionExpanded),
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints.tightFor(width: 30, height: 32),
              padding: EdgeInsets.zero,
              icon: Icon(_connectionExpanded ? Icons.expand_less : Icons.expand_more, size: 20, color: Colors.white70),
            ),
          ]),
          if (_connectionExpanded) ...[
            const SizedBox(height: 8),
            TextField(controller: _url, enabled: !_connected, keyboardType: TextInputType.url, decoration: const InputDecoration(labelText: 'URL хоста', hintText: 'http://192.168.1.10:8088')),
            const SizedBox(height: 7),
            TextField(controller: _token, enabled: !_connected, obscureText: true, decoration: const InputDecoration(labelText: 'Одноразовый секретный токен', prefixIcon: Icon(Icons.key))),
            const SizedBox(height: 9),
            SizedBox(width: double.infinity, child: FilledButton.icon(
              onPressed: _connecting ? null : (_connected ? _disconnect : _connect),
              icon: _connecting ? const SizedBox(width: 17, height: 17, child: CircularProgressIndicator(strokeWidth: 2)) : Icon(_connected ? Icons.link_off : Icons.link),
              label: Text(_connecting ? 'ПОДКЛЮЧЕНИЕ…' : (_connected ? 'ОТКЛЮЧИТЬСЯ' : 'ПОДКЛЮЧИТЬСЯ')),
            )),
            if (_connected) ...[
              const SizedBox(height: 8),
              Wrap(spacing: 6, runSpacing: 4, children: [
                _telemetryChip(Icons.computer, _telemetry['hostName']?.toString() ?? 'Хост'),
                _telemetryChip(Icons.desktop_windows, _telemetry['os']?.toString() ?? 'ОС'),
                _telemetryChip(Icons.people_alt_outlined, 'Сессии: ${_telemetry['activeSessions'] ?? 1}'),
                _telemetryChip(Icons.memory, 'CPU: $cpu%'),
                _telemetryChip(Icons.storage, 'RAM: ${(_telemetry['ramUsedGb'] as num?)?.toStringAsFixed(1) ?? '—'} / ${(_telemetry['ramFreeGb'] as num?)?.toStringAsFixed(1) ?? '—'} ГБ'),
                _telemetryChip(Icons.thermostat, 'CPU: $temperature°C'),
                if (_telemetry['batteryPercent'] != null) _telemetryChip(Icons.battery_charging_full, 'АКБ: ${_telemetry['batteryPercent']}%'),
                if (_telemetry['batteryTemperatureC'] is num) _telemetryChip(Icons.device_thermostat, 'АКБ: ${(_telemetry['batteryTemperatureC'] as num).toStringAsFixed(1)}°C'),
                _telemetryChip(Icons.public, 'Сеть 1.1.1.1: ${_telemetry['channelOnline'] == true ? 'ONLINE' : 'OFFLINE'}'),
              ]),
            ],
          ],
        ]),
      ),
    );
  }

  Widget _telemetryChip(IconData icon, String label) => Chip(avatar: Icon(icon, size: 15), label: Text(label, style: const TextStyle(fontSize: 11)));

  Widget _buildRemotePanel() {
    return ListView(padding: const EdgeInsets.all(14), children: [
      const Text('Быстрые действия', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
      const SizedBox(height: 9),
      GridView.count(
        crossAxisCount: MediaQuery.of(context).size.width > 760 ? 3 : 2,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        childAspectRatio: 1.5,
        children: [
          _macroCard(Icons.desktop_windows, 'Свернуть все окна', () => _runMacro('show_desktop', 'Свернуть все окна')),
          _macroCard(Icons.sync, 'Перезапустить прокси', () => _runMacro('restart_proxy', 'Прокси')),
          _macroCard(Icons.restart_alt, 'Перезапустить KRDP', () => _runMacro('restart_krdp', 'KRDP')),
          _macroCard(Icons.monitor, 'Выключить монитор', () => _runMacro('monitor_off', 'Монитор')),
          _macroCard(Icons.lock_outline, 'Заблокировать экран', () => _runMacro('lock_screen', 'Блокировка')),
        ],
      ),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(child: OutlinedButton.icon(onPressed: _connected && !_busy ? _adaptScreenToPhone : null, icon: const Icon(Icons.fit_screen), label: const Text('Подогнать экран ПК'))),
        const SizedBox(width: 8),
        Expanded(child: OutlinedButton.icon(onPressed: _connected && !_busy ? _restoreScreenResolution : null, icon: const Icon(Icons.settings_backup_restore), label: const Text('Восстановить'))),
      ]),
      const SizedBox(height: 10),
      const Text('Последние события', style: TextStyle(fontWeight: FontWeight.w800)),
      const SizedBox(height: 7),
      Container(
        constraints: const BoxConstraints(maxHeight: 180),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: const Color(0xFF08070D), borderRadius: BorderRadius.circular(12)),
        child: _events.isEmpty ? const Text('Событий пока нет.', style: TextStyle(color: Colors.white54)) : ListView.builder(
          shrinkWrap: true, itemCount: _events.length, itemBuilder: (_, index) => Padding(padding: const EdgeInsets.only(bottom: 5), child: Text(_events[index], style: const TextStyle(fontFamily: 'monospace', fontSize: 10))),
        ),
      ),
    ]);
  }

  Widget _macroCard(IconData icon, String label, VoidCallback action) => Card(
    child: InkWell(
      borderRadius: BorderRadius.circular(15),
      onTap: !_connected || _busy ? null : action,
      child: Padding(padding: const EdgeInsets.all(10), child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [Icon(icon, color: const Color(0xFFD8B4FE), size: 25), const SizedBox(height: 7), Text(label, textAlign: TextAlign.center, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700))])),
    ),
  );

  Widget _buildClipboardPanel() => ListView(padding: const EdgeInsets.all(14), children: [
        const Text('Двусторонний буфер обмена', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        TextField(controller: _clipboardText, minLines: 5, maxLines: 10, decoration: const InputDecoration(labelText: 'Текст буфера', hintText: 'Введи текст или получи его с хоста…')),
        const SizedBox(height: 10),
        FilledButton.icon(onPressed: _connected ? _sendClipboard : null, icon: const Icon(Icons.upload), label: const Text('ОТПРАВИТЬ НА ПК')),
        OutlinedButton.icon(onPressed: _connected ? _readClipboard : null, icon: const Icon(Icons.download), label: const Text('ЗАБРАТЬ С ПК')),
        const SizedBox(height: 8),
        Text('На Linux-хосте используется wl-copy/wl-paste с fallback на xclip. На Windows — PowerShell Set-Clipboard/Get-Clipboard.', style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant)),
      ]);

  Widget _buildFilesPanel() => ListView(padding: const EdgeInsets.all(14), children: [
        Row(children: [const Expanded(child: Text('BlackHydra_Drop', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800))), IconButton(onPressed: _connected ? () => _refreshFiles() : null, tooltip: 'Обновить', icon: const Icon(Icons.refresh))]),
        if (!Platform.isAndroid && !Platform.isIOS) ...[
          TextField(controller: _uploadPath, decoration: const InputDecoration(labelText: 'Путь к файлу на этом устройстве', hintText: '/home/user/Downloads/archive.zip')),
          const SizedBox(height: 8),
        ],
        FilledButton.icon(onPressed: _connected && !_busy && !_isUploading ? _uploadFile : null, icon: _isUploading ? const SizedBox(width: 17, height: 17, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.upload_file), label: Text(_isUploading ? 'ОТПРАВКА…' : ((Platform.isAndroid || Platform.isIOS) ? 'ВЫБРАТЬ И ОТПРАВИТЬ ФАЙЛ' : 'ОТПРАВИТЬ ФАЙЛ'))),
        if (_activeTransferKey != null) ...[
          const SizedBox(height: 12),
          Card(
            color: const Color(0xFF171020),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const Icon(Icons.sync, color: Color(0xFFD8B4FE)),
                  const SizedBox(width: 8),
                  Expanded(child: Text(_activeTransferName ?? 'Передача файла', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800))),
                  IconButton(onPressed: _cancelActiveTransfer, tooltip: 'Отменить и удалить', icon: const Icon(Icons.cancel_outlined, color: Colors.redAccent)),
                ]),
                Text(_transferStatus, style: const TextStyle(fontSize: 12, color: Colors.white70)),
                const SizedBox(height: 8),
                LinearProgressIndicator(value: (_transferProgress?.fraction ?? 0) > 0 ? _transferProgress!.fraction : null, minHeight: 7, borderRadius: BorderRadius.circular(9), color: const Color(0xFFB36BFF)),
                const SizedBox(height: 7),
                if (_transferProgress != null) Text(
                  '${_formatTransferBytes(_transferProgress!.transferredBytes)} / ${_formatTransferBytes(_transferProgress!.totalBytes)}  ·  ${(100 * _transferProgress!.fraction).toStringAsFixed(1)}%  ·  ${_formatTransferBytes(_transferProgress!.bytesPerSecond.round())}/с',
                  style: const TextStyle(fontSize: 11, color: Colors.white70),
                ),
                const Text('При кратковременном обрыве выполняются до 6 повторов; продолжение идёт с последнего подтверждённого сервером байта.', style: TextStyle(fontSize: 10, color: Color(0xFFD8B4FE))),
              ]),
            ),
          ),
        ],
        const SizedBox(height: 12),
        if (_isLoadingFiles)
          const Padding(padding: EdgeInsets.all(22), child: Center(child: CircularProgressIndicator()))
        else if (_files.isEmpty && !_hasFileMetadata)
          Padding(
            padding: const EdgeInsets.all(20),
            child: Text(
              _connected
                  ? 'Список пока не получен. Нажми «Обновить», чтобы повторить запрос.'
                  : 'Подключись к узлу, чтобы загрузить список файлов.',
              textAlign: TextAlign.center,
            ),
          )
        else if (_files.isEmpty)
          const Padding(padding: EdgeInsets.all(20), child: Text('Файлов пока нет.', textAlign: TextAlign.center))
        else ..._files.map((file) {
          final name = file['name']?.toString() ?? '';
          final size = (file['size'] as num?)?.toInt() ?? 0;
          return Card(child: ListTile(
            leading: const Icon(Icons.insert_drive_file_outlined, color: Color(0xFFCA9AFF)),
            title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(_formatTransferBytes(size)),
            trailing: IconButton(onPressed: _connected && !_busy ? () => _downloadFile(name, size) : null, tooltip: 'Скачать / продолжить', icon: const Icon(Icons.download)),
          ));
        }),
        const SizedBox(height: 8),
        Text('Потоковая передача без лимита размера файла. Загрузка отправляется чанками по 12 МиБ, сервер пишет на диск частями по 64 КиБ. При обрыве сохраняется .part и выполняется автоматическая докачка. Кнопка отмены удаляет незавершённую копию.', style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant)),
      ]);

  Widget _buildTerminalPanel() => ListView(padding: const EdgeInsets.all(14), children: [
        const Text('Экстренный терминал хоста', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
        const SizedBox(height: 7),
        const Text('По умолчанию терминал выключен на хосте. Владелец должен включить его в режиме Сервера и задать отдельный мастер-пароль. Команды запускаются без повышения привилегий от имени пользователя BLACK HYDRA.', style: TextStyle(fontSize: 11, color: Colors.white60)),
        const SizedBox(height: 10),
        TextField(controller: _terminalMasterPassword, obscureText: true, autocorrect: false, enableSuggestions: false, decoration: const InputDecoration(labelText: 'Мастер-пароль терминала', prefixIcon: Icon(Icons.password))),
        const SizedBox(height: 8),
        TextField(
          controller: _terminalCommand,
          minLines: 1,
          maxLines: 4,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(labelText: 'Команда для хоста', hintText: 'Например: uname -a'),
          onSubmitted: (_) => _busy ? null : _runTerminalCommand(),
        ),
        const SizedBox(height: 8),
        SizedBox(width: double.infinity, child: FilledButton.icon(
          onPressed: _connected && !_busy ? _runTerminalCommand : null,
          icon: _busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.play_arrow),
          label: const Text('ВЫПОЛНИТЬ КОМАНДУ'),
        )),
        const SizedBox(height: 12),
        Row(children: [const Expanded(child: Text('Потоковый вывод', style: TextStyle(fontWeight: FontWeight.w800))), TextButton(onPressed: () => setState(_terminalHistory.clear), child: const Text('Очистить'))]),
        Container(
          constraints: const BoxConstraints(minHeight: 180, maxHeight: 380),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: const Color(0xFF08070D), borderRadius: BorderRadius.circular(12), border: Border.all(color: const Color(0xFF392451))),
          child: _terminalHistory.isEmpty
              ? const Center(child: Text('Вывод появится после выполнения команды.', style: TextStyle(color: Colors.white54)))
              : ListView.builder(
                  shrinkWrap: true,
                  itemCount: _terminalHistory.length,
                  itemBuilder: (_, index) => SelectableText(_terminalHistory[index], style: TextStyle(fontFamily: 'monospace', fontSize: 11, color: _terminalHistory[index].startsWith('[error]') ? Colors.redAccent : Colors.greenAccent)),
                ),
        ),
        const SizedBox(height: 8),
        const Text('Защита: TLS/VPN обязателен вне доверенной LAN. Токен узла + отдельный мастер-пароль; пять неверных попыток блокируют терминал на 5 минут. Ограничение вывода 256 КиБ и тайм-аут 120 секунд.', style: TextStyle(fontSize: 11, color: Color(0xFFFFD98A))),
      ]);

  Widget _screenSurface({required bool fullScreen}) {
    return ValueListenableBuilder<Uint8List?>(
      valueListenable: _remoteScreenFrame,
      builder: (context, frame, _) {
        final surface = frame == null
            ? const Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.desktop_windows_outlined, size: 34, color: Color(0xFFD8B4FE)),
                  SizedBox(height: 7),
                  Text('ОЖИДАНИЕ КАДРА ПК', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 11, letterSpacing: 1)),
                  SizedBox(height: 4),
                  Text('Включи захват экрана в режиме Сервера', style: TextStyle(fontSize: 10, color: Colors.white60)),
                ]),
              )
            : Image.memory(frame, fit: BoxFit.contain, gaplessPlayback: true, filterQuality: FilterQuality.low);
        final requestedHeight = fullScreen ? double.infinity : (MediaQuery.of(context).size.width < 380 ? 112.0 : 142.0);
        return LayoutBuilder(builder: (context, constraints) {
          final surfaceHeight = fullScreen
              ? (constraints.maxHeight.isFinite ? constraints.maxHeight : MediaQuery.of(context).size.height)
              : requestedHeight;
          final surfaceSize = Size(constraints.maxWidth.isFinite ? constraints.maxWidth : MediaQuery.of(context).size.width, surfaceHeight);
          return Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: _onPointerDown,
              onPointerMove: (event) => _onPointerMove(event, surfaceSize),
              onPointerUp: (event) => _onPointerUp(event, surfaceSize),
              onPointerCancel: _onPointerCancel,
              child: Container(
                width: double.infinity,
                height: surfaceHeight,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: const Color(0xFF08060D),
                  borderRadius: BorderRadius.circular(fullScreen ? 0 : 14),
                  border: fullScreen ? null : Border.all(color: const Color(0xFF7546A4)),
                ),
                child: Stack(fit: StackFit.expand, children: [
                  surface,
                  if (_connected)
                    Positioned(
                      left: 8,
                      bottom: 7,
                      child: DecoratedBox(
                        decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(9)),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                          child: Text(_trackpadEnabled ? 'РЕЖИМ: TRACKPAD (ТАЧПАД)' : 'РЕЖИМ: DIRECT (КАСАНИЕ)', style: const TextStyle(color: Colors.greenAccent, fontSize: 9, fontWeight: FontWeight.w800)),
                        ),
                      ),
                    ),
                ]),
              ),
          );
        });
      },
    );
  }

  Future<void> _openFullscreenViewer() async {
    await Navigator.of(context).push<void>(MaterialPageRoute<void>(
      builder: (pageContext) => Scaffold(
        backgroundColor: const Color(0xFF08060D),
        body: SafeArea(
          child: Column(children: [
            Row(children: [
              IconButton(onPressed: () => Navigator.pop(pageContext), icon: const Icon(Icons.close)),
              const Expanded(child: Text('BLACK HYDRA · LIVE DESKTOP', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12, letterSpacing: 1))),
              IconButton(onPressed: _connected ? _openKeyboardOverlay : null, tooltip: 'Клавиатура ПК', icon: const Icon(Icons.keyboard_alt_outlined)),
            ]),
            Expanded(child: _screenSurface(fullScreen: true)),
            Padding(
              padding: const EdgeInsets.all(10),
              child: Text(_trackpadEnabled ? 'РЕЖИМ: TRACKPAD (ТАЧПАД)' : 'РЕЖИМ: DIRECT (КАСАНИЕ)', style: const TextStyle(color: Colors.greenAccent, fontSize: 11, fontWeight: FontWeight.w800)),
            ),
          ]),
        ),
      ),
    ));
  }

  Future<void> _openKeyboardOverlay() async {
    if (!_connected) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xF2171220),
      builder: (sheetContext) => KeyboardPanel(
        latchedModifiers: _latchedModifiers,
        onKey: _applyVirtualKey,
        onSendText: _sendKeyboardText,
        onClose: () => Navigator.pop(sheetContext),
        autoFocus: true,
      ),
    );
  }

  Widget _buildScreenPreview() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          const Expanded(child: Text('РАБОЧИЙ СТОЛ', style: TextStyle(fontSize: 10, letterSpacing: 1.1, fontWeight: FontWeight.w900))),
          SegmentedButton<bool>(
            showSelectedIcon: false,
            style: const ButtonStyle(visualDensity: VisualDensity.compact, textStyle: WidgetStatePropertyAll(TextStyle(fontSize: 10))),
            segments: const [
              ButtonSegment<bool>(value: false, label: Text('Direct')),
              ButtonSegment<bool>(value: true, label: Text('Trackpad')),
            ],
            selected: {_trackpadEnabled},
            onSelectionChanged: (value) {
              _directMoveTimer?.cancel();
              _directMoveTimer = null;
              _pendingDirectPoint = null;
              _pendingDirectSurfaceSize = null;
              setState(() => _trackpadEnabled = value.first);
            },
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints.tightFor(width: 32, height: 32),
            padding: EdgeInsets.zero,
            tooltip: 'На весь экран',
            onPressed: _openFullscreenViewer,
            icon: const Icon(Icons.fullscreen, size: 20),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints.tightFor(width: 32, height: 32),
            padding: EdgeInsets.zero,
            tooltip: 'Клавиатура ПК',
            onPressed: _connected ? _openKeyboardOverlay : null,
            icon: const Icon(Icons.keyboard_alt_outlined, size: 19),
          ),
        ]),
        _screenSurface(fullScreen: false),
      ]),
    );
  }

  Widget _buildKeyboardPanel() => ListView(padding: const EdgeInsets.all(12), children: [
        Row(children: [
          const Expanded(child: Text('Клавиатура удалённого ПК', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16))),
          TextButton(onPressed: _connected ? () async {
            for (final modifier in _latchedModifiers.toList()) {
              try { await _client?.sendKey(modifier, false); } on Object { /* best effort */ }
            }
            if (mounted) setState(() => _latchedModifiers.clear());
          } : null, child: const Text('Сброс модификаторов')),
        ]),
        if (!_connected)
          const Text('Подключись к хосту, чтобы отправлять клавиши.')
        else
          KeyboardPanel(
            latchedModifiers: _latchedModifiers,
            onKey: _applyVirtualKey,
            onSendText: _sendKeyboardText,
            onClose: () {},
          ),
        const SizedBox(height: 10),
        const Text('Буквы и обычный текст вводятся нативной клавиатурой телефона. Специальные клавиши и F1–F12 отправляются отдельно.', style: TextStyle(fontSize: 11, color: Colors.white60)),
      ]);

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 5,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final availableHeight = constraints.maxHeight.isFinite
              ? constraints.maxHeight
              : MediaQuery.of(context).size.height;
          // On compact phones/landscape, keep a guaranteed viewport for the
          // workspace and let the expanded connection details scroll instead
          // of overflowing the Column or squeezing the TabBarView to zero.
          final headerMaxHeight = availableHeight * 0.44;
          return Column(children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: headerMaxHeight),
              child: SingleChildScrollView(
                physics: const ClampingScrollPhysics(),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Padding(padding: const EdgeInsets.fromLTRB(12, 6, 12, 6), child: _connectionCard()),
                  _buildScreenPreview(),
                ]),
              ),
            ),
            Material(
              color: const Color(0xFF100D16),
              child: const TabBar(
                isScrollable: true,
                tabs: [
                  Tab(icon: Icon(Icons.desktop_windows_outlined), text: 'Экран'),
                  Tab(icon: Icon(Icons.folder_copy), text: 'Файлы'),
                  Tab(icon: Icon(Icons.content_paste), text: 'Буфер'),
                  Tab(icon: Icon(Icons.terminal), text: 'Терминал'),
                  Tab(icon: Icon(Icons.keyboard_alt_outlined), text: 'Клавиатура'),
                ],
              ),
            ),
            Expanded(child: TabBarView(children: [
              _buildRemotePanel(),
              _buildFilesPanel(),
              _buildClipboardPanel(),
              _buildTerminalPanel(),
              _buildKeyboardPanel(),
            ])),
          ]);
        },
      ),
    );
  }

}
