import 'dart:io';

import 'package:flutter/material.dart';

import '../models/connection_profile.dart';
import '../services/app_storage.dart';
import '../services/connection_service.dart';
import '../services/host_server.dart';
import '../widgets/hydra_brand.dart';
import 'game_screen.dart';
import 'mirror_screen.dart';
import 'profile_editor.dart';
import 'session_screen.dart';
import 'host_screen.dart';
import 'remote_tools_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.storage});
  final AppStorage storage;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late final HydraHostServer _hostServer = HydraHostServer();
  int _index = 0;
  int _roleIndex = 0;

  @override
  void dispose() {
    _hostServer.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _roleIndex = widget.storage.deviceRole == 'host' ? 1 : 0;
  }

  Future<void> _selectRole(int index) async {
    setState(() => _roleIndex = index);
    await widget.storage.updateSettings(deviceRole: index == 1 ? 'host' : 'client');
  }

  Future<void> _addProfile() async {
    final result = await showDialog<ProfileEditResult>(
      context: context,
      builder: (_) => const ProfileEditorDialog(),
    );
    if (result == null) return;
    await widget.storage.saveProfile(result.profile);
    if (result.updateToken) {
      await widget.storage.saveProfileToken(result.profile.id, result.token);
    }
    if (mounted) _message('Профиль «${result.profile.name}» сохранён.');
  }

  Future<void> _editProfile(ConnectionProfile profile) async {
    final result = await showDialog<ProfileEditResult>(
      context: context,
      builder: (_) => ProfileEditorDialog(profile: profile),
    );
    if (result == null) return;
    await widget.storage.saveProfile(result.profile);
    if (result.updateToken) {
      await widget.storage.saveProfileToken(result.profile.id, result.token);
    } else if (result.token.isEmpty) {
      // A blank token leaves the existing encrypted token untouched.
    }
    if (mounted) _message('Профиль обновлён.');
  }

  Future<void> _deleteProfile(ConnectionProfile profile) async {
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Удалить профиль?'),
        content: Text('Профиль «${profile.name}» и его локально сохранённый токен будут удалены.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Удалить')),
        ],
      ),
    );
    if (approved == true) await widget.storage.deleteProfile(profile.id);
  }

  Future<void> _connect(ConnectionProfile profile) async {
    try {
      final token = await widget.storage.readProfileToken(profile.id);
      profile.guacamoleUri(token: token); // Validate the profile before opening a session.
      if (!mounted) return;
      await Navigator.push<void>(
        context,
        MaterialPageRoute<void>(builder: (_) => SessionScreen(profile: profile, token: token)),
      );
    } on Object catch (error) {
      if (mounted) _message('Не удалось открыть сессию: $error');
    }
  }

  Future<void> _checkPort(ConnectionProfile profile) async {
    final result = await ConnectionService.checkPort(profile);
    if (!mounted) return;
    if (result.open) {
      _message('TCP ${profile.port} доступен на ${profile.host}: ${result.elapsed.inMilliseconds} мс. Это проверка TCP, не проверка авторизации Guacamole.');
    } else {
      _message('TCP ${profile.port} недоступен на ${profile.host}: ${result.error ?? 'тайм-аут'}');
    }
  }

  void _message(String value) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(value)));
  }

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[
      _DashboardPage(
        storage: widget.storage,
        server: _hostServer,
        onOpenHost: () => _selectRole(1),
        onAdd: _addProfile,
        onConnect: _connect,
        onGame: (profile) => Navigator.push<void>(
          context,
          MaterialPageRoute<void>(builder: (_) => GameScreen(profile: profile)),
        ),
        onNavigate: (index) => setState(() => _index = index),
      ),
      _ConnectionsPage(
        storage: widget.storage,
        onAdd: _addProfile,
        onConnect: _connect,
        onCheck: _checkPort,
        onEdit: _editProfile,
        onDelete: _deleteProfile,
        onGame: (profile) => Navigator.push<void>(
          context,
          MaterialPageRoute<void>(builder: (_) => GameScreen(profile: profile)),
        ),
      ),
      _ToolsPage(storage: widget.storage),
      const RemoteToolsScreen(),
    ];

    return Scaffold(
      appBar: AppBar(
        title: const HydraBrand(compact: true),
        actions: [
          IconButton(
            tooltip: 'Заблокировать приложение',
            onPressed: widget.storage.lock,
            icon: const Icon(Icons.lock_outline),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
            child: SegmentedButton<int>(
              segments: const [
                ButtonSegment(value: 0, icon: Icon(Icons.devices_other), label: Text('КЛИЕНТ')),
                ButtonSegment(value: 1, icon: Icon(Icons.dns_outlined), label: Text('СЕРВЕР (ХОСТ)')),
              ],
              selected: {_roleIndex},
              onSelectionChanged: (selection) => _selectRole(selection.first),
            ),
          ),
          Expanded(
            child: IndexedStack(
              index: _roleIndex,
              children: [
                IndexedStack(index: _index, children: pages),
                HostScreen(server: _hostServer),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: _roleIndex == 0
          ? NavigationBar(
              selectedIndex: _index,
              onDestinationSelected: (value) => setState(() => _index = value),
              destinations: const [
                NavigationDestination(icon: Icon(Icons.dashboard_outlined), selectedIcon: Icon(Icons.dashboard), label: 'Главная'),
                NavigationDestination(icon: Icon(Icons.devices_outlined), selectedIcon: Icon(Icons.devices), label: 'Подключения'),
                NavigationDestination(icon: Icon(Icons.tune), selectedIcon: Icon(Icons.tune), label: 'Инструменты'),
                NavigationDestination(icon: Icon(Icons.gamepad_outlined), selectedIcon: Icon(Icons.gamepad), label: 'Пульт'),
              ],
            )
          : null,
    );
  }
}

class _DashboardPage extends StatelessWidget {
  const _DashboardPage({
    required this.storage,
    required this.server,
    required this.onOpenHost,
    required this.onAdd,
    required this.onConnect,
    required this.onGame,
    required this.onNavigate,
  });

  final AppStorage storage;
  final HydraHostServer server;
  final VoidCallback onOpenHost;
  final VoidCallback onAdd;
  final ValueChanged<ConnectionProfile> onConnect;
  final ValueChanged<ConnectionProfile> onGame;
  final ValueChanged<int> onNavigate;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge(<Listenable>[storage, server]),
      builder: (context, _) {
        final profiles = storage.profiles;
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(22),
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xFF321A50), Color(0xFF17111F), Color(0xFF0F0E16)],
                ),
                border: Border.all(color: const Color(0xFF7442A8)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('ТВОИ УСТРОЙСТВА. ТВОЙ ДОСТУП.',
                      style: TextStyle(letterSpacing: 1.4, fontSize: 10, color: Color(0xFFD8B4FE))),
                  const SizedBox(height: 12),
                  Text('BLACK HYDRA', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w900)),
                  const SizedBox(height: 7),
                  Text('RDP для работы · Moonlight для игр · scrcpy для зеркалирования телефона',
                      style: TextStyle(color: Colors.white.withValues(alpha: .72))),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(onPressed: onAdd, icon: const Icon(Icons.add), label: const Text('Добавить ПК')),
                      OutlinedButton.icon(onPressed: () => onNavigate(1), icon: const Icon(Icons.devices), label: const Text('Подключения')),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Подключения',
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
                  ),
                ),
                Text('${profiles.length} сохранено', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
                const SizedBox(width: 8),
                IconButton(tooltip: 'Добавить подключение', onPressed: onAdd, icon: const Icon(Icons.add_circle_outline)),
              ],
            ),
            if (profiles.isEmpty)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('Сохранённых подключений пока нет.'),
                    const SizedBox(height: 8),
                    FilledButton.icon(onPressed: onAdd, icon: const Icon(Icons.add), label: const Text('Добавить ПК')),
                  ]),
                ),
              )
            else
              ...profiles.map((profile) => Card(
                    margin: const EdgeInsets.only(bottom: 9),
                    child: Padding(
                      padding: const EdgeInsets.all(11),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          const CircleAvatar(
                            radius: 19,
                            backgroundColor: Color(0xFF382052),
                            child: Icon(Icons.computer, color: Color(0xFFE9D5FF), size: 20),
                          ),
                          const SizedBox(width: 10),
                          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(profile.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800)),
                            Text('${profile.host}:${profile.port}${profile.guacPath}', maxLines: 1, overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant)),
                          ])),
                        ]),
                        const SizedBox(height: 9),
                        Row(children: [
                          Expanded(child: FilledButton.icon(
                            onPressed: () => onConnect(profile),
                            icon: const Icon(Icons.desktop_windows_outlined, size: 17),
                            label: const Text('RDP / Guac'),
                          )),
                          const SizedBox(width: 8),
                          Expanded(child: OutlinedButton.icon(
                            onPressed: () => onGame(profile),
                            icon: const Icon(Icons.sports_esports_outlined, size: 17),
                            label: const Text('Moonlight'),
                          )),
                        ]),
                      ]),
                    ),
                  )),
            const SizedBox(height: 7),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(children: [
                  Icon(
                    server.isRunning && server.clientCount > 0 ? Icons.groups : Icons.devices_outlined,
                    color: server.isRunning && server.clientCount > 0 ? Colors.greenAccent : Colors.white60,
                    size: 25,
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('Активные клиентские сессии', style: TextStyle(fontWeight: FontWeight.w800)),
                    Text(
                      server.isRunning
                          ? '${server.clientCount} подключённых клиента(ов) · порт ${server.port}'
                          : 'Локальный узел остановлен',
                      style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
                    ),
                  ])),
                  TextButton(onPressed: onOpenHost, child: const Text('Управлять')),
                ]),
              ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: () => onNavigate(3),
                icon: const Icon(Icons.gamepad_outlined),
                label: const Text('Открыть удалённый Пульт'),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'Безопасность: публичный доступ только по HTTPS. TCP-проверка порта не подтверждает, что сервер авторизует пользователя.',
              style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ],
        );
      },
    );
  }
}

class _ConnectionsPage extends StatelessWidget {
  const _ConnectionsPage({
    required this.storage,
    required this.onAdd,
    required this.onConnect,
    required this.onCheck,
    required this.onEdit,
    required this.onDelete,
    required this.onGame,
  });

  final AppStorage storage;
  final VoidCallback onAdd;
  final ValueChanged<ConnectionProfile> onConnect;
  final ValueChanged<ConnectionProfile> onCheck;
  final ValueChanged<ConnectionProfile> onEdit;
  final ValueChanged<ConnectionProfile> onDelete;
  final ValueChanged<ConnectionProfile> onGame;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: storage,
      builder: (context, _) {
        final profiles = storage.profiles;
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Row(
              children: [
                Expanded(child: Text('Сохранённые устройства', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800))),
                FilledButton.tonalIcon(onPressed: onAdd, icon: const Icon(Icons.add), label: const Text('Добавить')),
              ],
            ),
            const SizedBox(height: 12),
            if (profiles.isEmpty)
              const Card(child: Padding(padding: EdgeInsets.all(18), child: Text('Создай первый профиль: адрес, порт и путь /guacamole/.')))
            else
              ...profiles.map((profile) => Card(
                    margin: const EdgeInsets.only(bottom: 12),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.computer, color: Color(0xFFCB9BFF), size: 28),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Text(profile.name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                                  Text('${profile.host}:${profile.port}${profile.guacPath}', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 11)),
                                ]),
                              ),
                              PopupMenuButton<String>(
                                onSelected: (action) {
                                  if (action == 'edit') onEdit(profile);
                                  if (action == 'delete') onDelete(profile);
                                },
                                itemBuilder: (_) => const [
                                  PopupMenuItem(value: 'edit', child: Text('Изменить')),
                                  PopupMenuItem(value: 'delete', child: Text('Удалить')),
                                ],
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              FilledButton.icon(onPressed: () => onConnect(profile), icon: const Icon(Icons.play_arrow), label: const Text('RDP')),
                              OutlinedButton.icon(onPressed: () => onCheck(profile), icon: const Icon(Icons.network_check), label: const Text('Проверить порт')),
                              OutlinedButton.icon(onPressed: () => onGame(profile), icon: const Icon(Icons.sports_esports), label: const Text('Игры')),
                            ],
                          ),
                        ],
                      ),
                    ),
                  )),
          ],
        );
      },
    );
  }
}

class _ToolsPage extends StatefulWidget {
  const _ToolsPage({required this.storage});
  final AppStorage storage;

  @override
  State<_ToolsPage> createState() => _ToolsPageState();
}

class _ToolsPageState extends State<_ToolsPage> {
  late final TextEditingController _bundle;
  bool _busy = false;
  String _output = '';

  @override
  void initState() {
    super.initState();
    _bundle = TextEditingController(text: widget.storage.serverBundlePath);
  }

  @override
  void dispose() {
    _bundle.dispose();
    super.dispose();
  }

  Future<void> _savePath() async {
    await widget.storage.updateSettings(serverBundlePath: _bundle.text.trim());
    _message('Путь сохранён.');
  }

  Future<void> _runStack(bool start) async {
    if (Platform.isAndroid) {
      _message('Android-клиент не запускает Docker-хост. Запусти серверный комплект на Windows/Linux.');
      return;
    }
    await _savePath();
    setState(() { _busy = true; _output = ''; });
    try {
      final result = await ConnectionService.runDockerCompose(_bundle.text.trim(), start: start);
      setState(() => _output = '${result.stdout}\n${result.stderr}'.trim());
      if (result.exitCode != 0) _message('Docker Compose завершился с кодом ${result.exitCode}.');
      else _message(start ? 'Серверный стек запущен.' : 'Серверный стек остановлен.');
    } on Object catch (error) {
      setState(() => _output = error.toString());
      _message(error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _message(String value) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(value)));
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.storage,
      builder: (context, _) => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(15),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Серверный стек Guacamole', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 6),
                  Text(
                    Platform.isAndroid
                        ? 'Android поддерживает встроенный HTTP/WebSocket-хост и захват экрана через MediaProjection/Accessibility. Docker-стек Guacamole запускай отдельно на Windows/Linux.'
                        : 'Укажи путь к папке серверного комплекта. На CachyOS первый запуск автоматически вызывает scripts/install.sh; на macOS нужен Docker Desktop и подготовленный .env; на Windows стек можно запускать после первичной инициализации .env и базы в Linux/WSL.',
                    style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _bundle,
                    decoration: const InputDecoration(
                      labelText: 'Путь к папке серверного комплекта',
                      hintText: '/home/user/BLACK_HYDRA_1.0.0',
                      prefixIcon: Icon(Icons.folder_open),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(onPressed: _savePath, icon: const Icon(Icons.save), label: const Text('Сохранить путь')),
                      FilledButton.icon(
                        onPressed: _busy ? null : () => _runStack(true),
                        icon: const Icon(Icons.play_arrow),
                        label: const Text('Запустить стек'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : () => _runStack(false),
                        icon: const Icon(Icons.stop),
                        label: const Text('Остановить стек'),
                      ),
                    ],
                  ),
                  if (_busy) const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator()),
                  if (_output.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(10),
                      width: double.infinity,
                      decoration: BoxDecoration(color: const Color(0xFF09080D), borderRadius: BorderRadius.circular(10)),
                      child: SelectableText(_output, style: const TextStyle(fontFamily: 'monospace', fontSize: 11)),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          Card(
            child: ListTile(
              leading: const Icon(Icons.screen_share, color: Color(0xFFCA9AFF)),
              title: const Text('Телефон → ПК · scrcpy'),
              subtitle: const Text('Зеркалировать экран телефона на этот компьютер через ADB.'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push<void>(context, MaterialPageRoute<void>(builder: (_) => const MirrorScreen())),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.sports_esports, color: Color(0xFFCA9AFF)),
              title: const Text('Игровой поток · Moonlight'),
              subtitle: const Text('Открыть клиент и настроить подключение к Sunshine.'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push<void>(context, MaterialPageRoute<void>(builder: (_) => const GameScreen())),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.folder_special),
              title: const Text('Локальные данные'),
              subtitle: SelectableText(widget.storage.dataDirectory),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'Вкладка «Сервер (Хост)» запускает встроенный HTTP/WebSocket-узел BLACK HYDRA без Docker. Дополнительный Docker-стек Guacamole управляется здесь отдельно; сам RDP-сервер KDE KRDP или Windows Remote Desktop включается в настройках ОС.',
            style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
