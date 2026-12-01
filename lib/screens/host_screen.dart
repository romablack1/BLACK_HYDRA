import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../services/host_platform_bridge.dart';
import '../services/host_server.dart';

class HostScreen extends StatefulWidget {
  const HostScreen({super.key, required this.server});

  final HydraHostServer server;

  @override
  State<HostScreen> createState() => _HostScreenState();
}

class _HostScreenState extends State<HostScreen> with WidgetsBindingObserver {
  HydraHostServer get _server => widget.server;
  final TextEditingController _port = TextEditingController(text: '8088');
  final TextEditingController _terminalMasterPassword = TextEditingController();
  bool _allowLan = true;
  bool _accessibilityEnabled = false;
  bool _busy = false;
  bool _terminalEnabled = false;
  bool _iosStatusLoaded = false;
  bool _iosJailbroken = false;
  bool _trollVncAvailable = false;
  bool _iosStatusBusy = false;
  Future<void>? _iosStatusFuture;
  List<String> _iosJailbreakSignals = const [];
  List<String> _accessUrls = const [];

  @override
  void initState() {
    super.initState();
    _loadSavedHostPort();
    WidgetsBinding.instance.addObserver(this);
    _refreshAccessibility();
    _refreshIOSStatus();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshAccessibility();
      _refreshIOSStatus();
    }
  }

  Future<void> _refreshAccessibility() async {
    if (!HostPlatformBridge.isSupported) return;
    final enabled = await HostPlatformBridge.isAccessibilityEnabled();
    if (mounted) setState(() => _accessibilityEnabled = enabled);
  }

  Future<void> _refreshIOSStatus() {
    if (!Platform.isIOS) return Future<void>.value();
    final pending = _iosStatusFuture;
    if (pending != null) return pending;
    final future = _loadIOSStatus();
    _iosStatusFuture = future;
    return future.whenComplete(() => _iosStatusFuture = null);
  }

  Future<void> _loadIOSStatus() async {
    if (mounted) setState(() => _iosStatusBusy = true);
    var jailbroken = false;
    var signals = <String>[];
    var trollVnc = false;
    try {
      final result = await HostPlatformBridge.checkIOSJailbreak();
      jailbroken = result['jailbroken'] == true;
      final rawSignals = result['signals'];
      if (rawSignals is List) signals = rawSignals.map((item) => item.toString()).toList();
      if (jailbroken) {
        Socket? socket;
        try {
          socket = await Socket.connect(InternetAddress.loopbackIPv4, 5901, timeout: const Duration(milliseconds: 900));
          trollVnc = true;
        } on Object {
          trollVnc = false;
        } finally {
          socket?.destroy();
        }
      }
    } on Object catch (error) {
      signals = <String>['Проверка недоступна: $error'];
    }
    if (mounted) {
      setState(() {
        _iosJailbroken = jailbroken;
        _iosJailbreakSignals = signals;
        _trollVncAvailable = trollVnc;
        _iosStatusLoaded = true;
        _iosStatusBusy = false;
      });
    }
  }

  Future<void> _loadSavedHostPort() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final file = File('${dir.path}/last_host_port.txt');
      if (await file.exists()) {
        final saved = (await file.readAsString()).trim();
        if (saved.isNotEmpty && mounted) setState(() => _port.text = saved);
      }
    } catch (_) {}
  }

  Future<void> _saveHostPort(String port) async {
    try {
      final dir = await getApplicationSupportDirectory();
      await File('${dir.path}/last_host_port.txt').writeAsString(port.trim());
    } catch (_) {}
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _port.dispose();
    _terminalMasterPassword.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    if (Platform.isIOS) {
      await _refreshIOSStatus();
      if (!_iosJailbroken) {
        _toast('На обычной iOS доступен только режим Клиента. Для режима Хоста требуется совместимый jailbreak.');
        return;
      }
    }
    final parsed = int.tryParse(_port.text.trim());
    if (parsed == null || parsed < 1024 || parsed > 65535) {
      _toast('Выбери пользовательский порт от 1024 до 65535.');
      return;
    }
    await _saveHostPort(parsed.toString());
    setState(() => _busy = true);
    try {
      await _server.start(port: parsed, allowLan: _allowLan);
      final urls = await _server.localAccessUrls();
      if (mounted) setState(() => _accessUrls = urls);
      _toast('BLACK HYDRA NODE запущен на порту ${_server.port}.');
    } on SocketException catch (error) {
      _toast('Не удалось открыть порт: ${error.message}');
    } on Object catch (error) {
      _toast('Ошибка запуска узла: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _stop() async {
    setState(() => _busy = true);
    try {
      await _server.stop();
      if (mounted) setState(() { _accessUrls = const []; _terminalEnabled = false; });
      _terminalMasterPassword.clear();
      _toast('Узел остановлен, токен отозван.');
    } on Object catch (error) {
      _toast('Ошибка остановки: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copyToken() async {
    final token = _server.token;
    if (token == null) return;
    await Clipboard.setData(ClipboardData(text: token));
    _toast('Секретный токен скопирован. Не отправляй его посторонним.');
  }

  Future<void> _copyUrls() async {
    final urls = _accessUrls.isNotEmpty ? _accessUrls : await _server.localAccessUrls();
    if (urls.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: urls.join('\n')));
    _toast('Ссылки узла скопированы. Открывай их только в доверенной сети.');
  }

  Future<void> _configureRemoteTerminal(bool enabled) async {
    try {
      if (enabled) {
        if (_terminalMasterPassword.text.length < 14) {
          _toast('Для удалённого терминала нужен мастер-пароль длиной не менее 14 символов.');
          setState(() => _terminalEnabled = false);
          return;
        }
        await _server.configureRemoteTerminal(enabled: true, masterPassword: _terminalMasterPassword.text);
        _terminalMasterPassword.clear();
        if (mounted) setState(() => _terminalEnabled = true);
        _toast('Удалённый терминал включён. Пароль хранится только до остановки узла.');
      } else {
        await _server.configureRemoteTerminal(enabled: false);
        if (mounted) setState(() => _terminalEnabled = false);
        _toast('Удалённый терминал выключен.');
      }
    } on Object catch (error) {
      if (mounted) setState(() => _terminalEnabled = false);
      _toast('Не удалось изменить доступ к терминалу: $error');
    }
  }

  Future<void> _toggleCapture() async {
    if (!_server.isRunning) {
      _toast('Сначала запусти узел.');
      return;
    }
    setState(() => _busy = true);
    try {
      final wasEnabled = _server.captureEnabled;
      final enabled = await _server.setScreenCaptureEnabled(!wasEnabled);
      if (wasEnabled) {
        _toast('Захват экрана остановлен.');
      } else if (enabled) {
        _toast(Platform.isAndroid
            ? 'Захват включён после системного разрешения Android.'
            : 'Захват рабочего стола включён.');
      } else {
        _toast('Системное разрешение на захват не выдано.');
      }
    } on Object catch (error) {
      _toast('Не удалось изменить захват экрана: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openAccessibility() async {
    try {
      await HostPlatformBridge.openAccessibilitySettings();
      _toast('В системных настройках включи BLACK HYDRA Accessibility.');
    } on Object catch (error) {
      _toast('Не удалось открыть настройки Accessibility: $error');
    }
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _server,
      builder: (context, _) {
        final running = _server.isRunning;
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 26),
          children: [
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(22),
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xFF351756), Color(0xFF17111F), Color(0xFF0F0E16)],
                ),
                border: Border.all(color: const Color(0xFF8A4DC1)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    const Icon(Icons.dns_rounded, color: Color(0xFFE9D5FF), size: 30),
                    const SizedBox(width: 10),
                    Expanded(child: Text('BLACK HYDRA NODE', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w900))),
                    _StatusPill(running: running),
                  ]),
                  const SizedBox(height: 8),
                  Text(
                    'Встроенный HTTP + WebSocket узел. Клиент открывает адаптивную панель, получает телеметрию и отправляет ограниченные события.',
                    style: TextStyle(color: Colors.white.withValues(alpha: .75)),
                  ),
                ],
              ),
            ),
            if (Platform.isIOS) ...[
              const SizedBox(height: 12),
              _sectionTitle(context, 'Проверка iOS / Jailbreak'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Icon(_iosJailbroken ? Icons.verified_user : Icons.phonelink_lock, color: _iosJailbroken ? Colors.greenAccent : Colors.orangeAccent),
                      const SizedBox(width: 8),
                      Expanded(child: Text(!_iosStatusLoaded ? 'Проверка состояния устройства…' : (_iosJailbroken ? 'Jailbreak обнаружен — Host разрешён' : 'Jailbreak не обнаружен — доступен только Клиент'), style: const TextStyle(fontWeight: FontWeight.w800))),
                      if (_iosStatusBusy) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                    ]),
                    const SizedBox(height: 8),
                    if (_iosJailbreakSignals.isNotEmpty)
                      Text('Признаки: ${_iosJailbreakSignals.join(', ')}', style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant)),
                    if (!_iosJailbroken)
                      const Text('На обычной iOS системная песочница не позволяет запустить полноценный сервер управления экраном. Используй BLACK HYDRA как клиент; для локального управления телефоном доступны системные функции AssistiveTouch и штатное зеркалирование.', style: TextStyle(fontSize: 12, color: Color(0xFFFFD98A))),
                    if (_iosJailbroken) ...[
                      const SizedBox(height: 6),
                      Row(children: [
                        Icon(_trollVncAvailable ? Icons.check_circle : Icons.info_outline, color: _trollVncAvailable ? Colors.greenAccent : Colors.orangeAccent, size: 18),
                        const SizedBox(width: 7),
                        Expanded(child: Text(_trollVncAvailable ? 'TrollVNC отвечает на 127.0.0.1:5901' : 'TrollVNC не обнаружен на 127.0.0.1:5901', style: const TextStyle(fontSize: 12))),
                      ]),
                      const SizedBox(height: 6),
                      const Text('BLACK HYDRA проверяет уже запущенный VNC-сервис. Запуск TrollVNC и приватная инъекция IOHIDEvent/BackBoardd из приложения не выполняются.', style: TextStyle(fontSize: 11, color: Color(0xFFFFD98A))),
                    ],
                    const SizedBox(height: 8),
                    OutlinedButton.icon(onPressed: _iosStatusBusy ? null : _refreshIOSStatus, icon: const Icon(Icons.refresh), label: const Text('Проверить снова')),
                  ]),
                ),
              ),
            ],
            const SizedBox(height: 14),
            _sectionTitle(context, 'Настройки узла'),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  TextField(
                    controller: _port,
                    enabled: !running,
                    keyboardType: TextInputType.number,
                    onChanged: (value) {
                      final parsed = int.tryParse(value.trim());
                      if (parsed != null && parsed >= 1024 && parsed <= 65535) unawaited(_saveHostPort(value));
                    },
                    decoration: const InputDecoration(labelText: 'Локальный порт', helperText: 'Последний корректный порт сохраняется локально. По умолчанию 8088; reverse proxy можно направить на 443 → 8088.'),
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    value: _allowLan,
                    onChanged: running ? null : (value) => setState(() => _allowLan = value),
                    title: const Text('Разрешить доступ из локальной сети'),
                    subtitle: const Text('Слушать 0.0.0.0. Выключи, если нужен только localhost.'),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _busy || (Platform.isIOS && (!_iosStatusLoaded || !_iosJailbroken)) ? null : (running ? _stop : _start),
                      icon: _busy
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                          : Icon(running ? Icons.stop_circle_outlined : Icons.play_circle_fill),
                      label: Text(running ? 'ОСТАНОВИТЬ УЗЕЛ' : 'ЗАПУСТИТЬ УЗЕЛ'),
                      style: FilledButton.styleFrom(backgroundColor: running ? const Color(0xFF7F1D3A) : null),
                    ),
                  ),
                ]),
              ),
            ),
            const SizedBox(height: 12),
            _sectionTitle(context, 'Экстренный терминал'),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    value: _terminalEnabled,
                    onChanged: _busy || Platform.isAndroid || Platform.isIOS ? null : _configureRemoteTerminal,
                    title: const Text('Разрешить удалённый терминал', style: TextStyle(fontWeight: FontWeight.w800)),
                    subtitle: Text(_terminalEnabled ? 'Включён до остановки узла. Требует мастер-пароль для каждой команды.' : 'По умолчанию выключен. Включай только на доверенной сети.'),
                  ),
                  if (Platform.isAndroid || Platform.isIOS) ...[
                    const Text('Удалённая командная оболочка недоступна на мобильных хостах. Используй хост Windows, Linux или macOS.', style: TextStyle(fontSize: 11, color: Color(0xFFFFD98A))),
                  ] else if (!_terminalEnabled) ...[
                    TextField(
                      controller: _terminalMasterPassword,
                      obscureText: true,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: const InputDecoration(labelText: 'Мастер-пароль (минимум 14 символов)', prefixIcon: Icon(Icons.password)),
                    ),
                    const SizedBox(height: 8),
                    const Text('Команды запускаются от имени текущего пользователя, без автоматического повышения привилегий. Пароль хешируется PBKDF2 и хранится только в памяти; после остановки узла доступ выключается.', style: TextStyle(fontSize: 11, color: Color(0xFFFFD98A))),
                  ],
                ]),
              ),
            ),
            if (running) ...[
              const SizedBox(height: 12),
              _sectionTitle(context, 'Доступ и безопасность'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('Секретный токен', style: TextStyle(fontWeight: FontWeight.w800)),
                    const SizedBox(height: 7),
                    SelectableText(_server.token ?? '', style: const TextStyle(fontFamily: 'monospace', fontSize: 11, color: Color(0xFFD8B4FE))),
                    const SizedBox(height: 8),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      OutlinedButton.icon(onPressed: _copyToken, icon: const Icon(Icons.key), label: const Text('Скопировать токен')),
                      OutlinedButton.icon(onPressed: _copyUrls, icon: const Icon(Icons.link), label: const Text('Скопировать ссылки')),
                    ]),
                    if (_accessUrls.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      const Text('Адреса в локальной сети', style: TextStyle(fontWeight: FontWeight.w700)),
                      const SizedBox(height: 4),
                      ..._accessUrls.map((url) => Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: SelectableText(url, style: const TextStyle(fontFamily: 'monospace', fontSize: 10, color: Color(0xFFD8B4FE))),
                          )),
                    ],
                    const Divider(height: 22),
                    Text('Имя хоста: ${_server.hostName}'),
                    Text('ОС: ${_server.operatingSystem}'),
                    Text('Порт: ${_server.port}'),
                    Text('Активные сессии: ${_server.clientCount}'),
                    const SizedBox(height: 8),
                    const Text(
                      'Токен проверяется на каждом HTTP/WebSocket-запросе, но сам по себе не шифрует трафик. Не публикуй HTTP-порт в Интернет напрямую. Для внешнего подключения настрой HTTPS reverse proxy/Caddy на 443 или используй личный VPN.',
                      style: TextStyle(fontSize: 11, color: Color(0xFFFFD98A)),
                    ),
                  ]),
                ),
              ),
            ],
            const SizedBox(height: 12),
            _sectionTitle(context, 'Захват экрана'),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(
                    Platform.isAndroid
                        ? 'Android: на Android 13+ сначала разреши уведомление о видимой трансляции, затем подтверди MediaProjection для каждого сеанса. Кадры получают только авторизованные WebSocket-клиенты.'
                        : Platform.isIOS
                            ? 'iOS: обычный режим не предоставляет захват экрана хостом. На совместимом jailbreak можно использовать отдельно установленный и вручную запущенный TrollVNC; BLACK HYDRA проверяет его локальный порт 5901.'
                            : 'Windows: PowerShell/System.Drawing. Linux KDE Wayland: KWin ScreenShot2 через D-Bus; fallback grim (wlroots/Hyprland), затем spectacle с тайм-аутом. macOS: /usr/sbin/screencapture; требуется разрешение «Запись экрана». Кадры отправляются не чаще чем раз в 3 секунды, пока захват включён.',
                    style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12),
                  ),
                  const SizedBox(height: 10),
                  if (Platform.isAndroid) ...[
                    OutlinedButton.icon(
                      onPressed: _openAccessibility,
                      icon: const Icon(Icons.touch_app),
                      label: const Text('Включить службу управления (Accessibility)'),
                    ),
                    const SizedBox(height: 6),
                    Row(children: [
                      Icon(_accessibilityEnabled ? Icons.check_circle : Icons.info_outline, color: _accessibilityEnabled ? Colors.greenAccent : Colors.orangeAccent, size: 18),
                      const SizedBox(width: 7),
                      Text(_accessibilityEnabled ? 'Accessibility включена' : 'Accessibility выключена'),
                      const Spacer(),
                      TextButton(onPressed: _refreshAccessibility, child: const Text('Обновить')),
                    ]),
                  ],
                  if (Platform.isIOS)
                    OutlinedButton.icon(
                      onPressed: _iosStatusBusy ? null : _refreshIOSStatus,
                      icon: const Icon(Icons.videocam),
                      label: Text(_trollVncAvailable ? 'TrollVNC доступен на порту 5901' : 'Проверить TrollVNC'),
                    )
                  else
                    FilledButton.tonalIcon(
                      onPressed: _busy || !running ? null : _toggleCapture,
                      icon: Icon(_server.captureEnabled ? Icons.stop_screen_share : Icons.screen_share),
                      label: Text(_server.captureEnabled ? 'ОСТАНОВИТЬ ЗАХВАТ' : 'РАЗРЕШИТЬ ЗАХВАТ ЭКРАНА'),
                    ),
                ]),
              ),
            ),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: _sectionTitle(context, 'Живой журнал событий')),
              Text('${_server.logs.length} событий', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 11)),
            ]),
            Card(
              child: SizedBox(
                height: 260,
                child: _server.logs.isEmpty
                    ? const Center(child: Text('Событий пока нет.'))
                    : ListView.separated(
                        reverse: false,
                        padding: const EdgeInsets.all(10),
                        itemCount: _server.logs.length,
                        separatorBuilder: (_, __) => const Divider(height: 8),
                        itemBuilder: (context, index) {
                          final entry = _server.logs[index];
                          final color = switch (entry.level) {
                            'error' => Colors.redAccent,
                            'warning' => Colors.amberAccent,
                            'success' => Colors.greenAccent,
                            _ => Theme.of(context).colorScheme.onSurfaceVariant,
                          };
                          return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(entry.timeLabel, style: const TextStyle(fontFamily: 'monospace', fontSize: 10, color: Colors.white54)),
                            const SizedBox(width: 9),
                            Expanded(child: Text(entry.message, style: TextStyle(fontSize: 11, color: color))),
                          ]);
                        },
                      ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'Клавиатура и мышь Windows/Linux управляются через системные API и доступные ydotool/wtype. Терминал требует отдельного включения и мастер-пароля. На Android касания и системные действия доступны только после явного включения Accessibility пользователем.',
              style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ],
        );
      },
    );
  }

  Widget _sectionTitle(BuildContext context, String title) => Padding(
        padding: const EdgeInsets.only(left: 2, bottom: 7),
        child: Text(title, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
      );
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.running});
  final bool running;

  @override
  Widget build(BuildContext context) {
    final color = running ? Colors.greenAccent : Colors.white54;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(color: color.withValues(alpha: .12), borderRadius: BorderRadius.circular(30), border: Border.all(color: color.withValues(alpha: .4))),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.circle, size: 8, color: color),
        const SizedBox(width: 6),
        Text(running ? 'ОНЛАЙН' : 'ОФЛАЙН', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: color)),
      ]),
    );
  }
}
