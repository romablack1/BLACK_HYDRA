import 'package:flutter/material.dart';

import '../models/connection_profile.dart';

class ProfileEditResult {
  const ProfileEditResult({
    required this.profile,
    required this.token,
    required this.updateToken,
  });
  final ConnectionProfile profile;
  final String token;
  final bool updateToken;
}

class ProfileEditorDialog extends StatefulWidget {
  const ProfileEditorDialog({super.key, this.profile});
  final ConnectionProfile? profile;

  @override
  State<ProfileEditorDialog> createState() => _ProfileEditorDialogState();
}

class _ProfileEditorDialogState extends State<ProfileEditorDialog> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _server;
  late final TextEditingController _port;
  late final TextEditingController _path;
  final _token = TextEditingController();
  bool _https = true;
  bool _forwardTokenAsQuery = false;
  bool _clearToken = false;
  bool _showToken = false;

  @override
  void initState() {
    super.initState();
    final p = widget.profile;
    _name = TextEditingController(text: p?.name ?? 'Домашний ПК');
    _server = TextEditingController(text: p?.serverUrl ?? '');
    _port = TextEditingController(text: '${p?.port ?? 443}');
    _path = TextEditingController(text: p?.guacPath ?? '/guacamole/');
    _https = p?.useHttps ?? true;
    _forwardTokenAsQuery = p?.forwardTokenAsQuery ?? false;
  }

  @override
  void dispose() {
    _name.dispose();
    _server.dispose();
    _port.dispose();
    _path.dispose();
    _token.dispose();
    super.dispose();
  }

  String? _validatePort(String? value) {
    final port = int.tryParse(value ?? '');
    if (port == null || port < 1 || port > 65535) return 'Порт должен быть от 1 до 65535.';
    return null;
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    final port = int.parse(_port.text.trim());
    final profile = ConnectionProfile(
      id: widget.profile?.id ?? DateTime.now().microsecondsSinceEpoch.toString(),
      name: _name.text.trim(),
      serverUrl: _server.text.trim(),
      port: port,
      guacPath: _path.text.trim().isEmpty ? '/guacamole/' : _path.text.trim(),
      useHttps: _https,
      forwardTokenAsQuery: _forwardTokenAsQuery,
    );
    try {
      profile.guacamoleUri();
    } on Object catch (error) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.toString())));
      return;
    }
    Navigator.pop(
      context,
      ProfileEditResult(
        profile: profile,
        token: _token.text,
        updateToken: _token.text.trim().isNotEmpty || _clearToken || widget.profile == null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.profile != null;
    return AlertDialog(
      title: Text(editing ? 'Изменить подключение' : 'Новое подключение'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Form(
            key: _form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: _name,
                  decoration: const InputDecoration(labelText: 'Название профиля'),
                  validator: (v) => v == null || v.trim().isEmpty ? 'Укажи название.' : null,
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(value: true, label: Text('HTTPS')),
                          ButtonSegment(value: false, label: Text('HTTP (локально)')),
                        ],
                        selected: {_https},
                        onSelectionChanged: (value) => setState(() => _https = value.first),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: _server,
                  decoration: const InputDecoration(
                    labelText: 'Адрес сервера',
                    hintText: 'remote.example.com или 192.168.1.50',
                    prefixIcon: Icon(Icons.dns_outlined),
                  ),
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) return 'Укажи хост сервера.';
                    try {
                      final raw = value.contains('://') ? value : '${_https ? 'https' : 'http'}://$value';
                      final uri = Uri.parse(raw);
                      if (!uri.hasAuthority || uri.host.isEmpty) return 'Некорректный адрес.';
                      if (uri.userInfo.isNotEmpty) return 'Не помещай пароль в URL.';
                    } on FormatException {
                      return 'Некорректный адрес.';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: _port,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Порт Guacamole / HTTPS',
                    hintText: '443',
                    prefixIcon: Icon(Icons.settings_ethernet),
                  ),
                  validator: _validatePort,
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: _path,
                  decoration: const InputDecoration(
                    labelText: 'Путь Guacamole',
                    hintText: '/guacamole/',
                    prefixIcon: Icon(Icons.route_outlined),
                  ),
                  validator: (v) => v != null && !v.startsWith('/') ? 'Путь должен начинаться с /.' : null,
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: _token,
                  obscureText: !_showToken,
                  decoration: InputDecoration(
                    labelText: editing ? 'Обновить токен портала (необязательно)' : 'Токен портала (необязательно)',
                    helperText: 'Хранится в AES-GCM vault. Сам по себе не является логином Guacamole.',
                    suffixIcon: IconButton(
                      onPressed: () => setState(() => _showToken = !_showToken),
                      icon: Icon(_showToken ? Icons.visibility_off : Icons.visibility),
                    ),
                  ),
                ),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: _forwardTokenAsQuery,
                  onChanged: (v) => setState(() => _forwardTokenAsQuery = v ?? false),
                  title: const Text('Передавать токен порталу как ?token='),
                  subtitle: const Text('Включай только если твой собственный портал специально поддерживает этот параметр. В URL он может попасть в историю браузера и журналы.'),
                ),
                if (editing) CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: _clearToken,
                  onChanged: (v) => setState(() => _clearToken = v ?? false),
                  title: const Text('Удалить сохранённый токен'),
                ),
                const SizedBox(height: 5),
                Text(
                  'Порт 443 используется только если твой HTTPS-сервер действительно слушает 443. Номер порта не обходит сетевые ограничения. HTTP оставляй только для доверенной локальной сети и тестов.',
                  style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Отмена')),
        FilledButton.icon(onPressed: _save, icon: const Icon(Icons.save_outlined), label: const Text('Сохранить')),
      ],
    );
  }
}
