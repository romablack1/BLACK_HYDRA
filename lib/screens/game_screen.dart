import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/connection_profile.dart';
import '../services/connection_service.dart';

class GameScreen extends StatefulWidget {
  const GameScreen({super.key, this.profile});
  final ConnectionProfile? profile;

  @override
  State<GameScreen> createState() => _GameScreenState();
}

class _GameScreenState extends State<GameScreen> {
  late final TextEditingController _host;
  late final TextEditingController _sunshinePort;
  int _quality = 1;
  bool _busy = false;

  static const _qualities = <({String name, String details, int bitrate})>[
    (name: 'Эконом', details: '720p · 30 FPS · 4 Мбит/с', bitrate: 4),
    (name: 'Баланс', details: '1080p · 30 FPS · 8 Мбит/с', bitrate: 8),
    (name: 'Плавно', details: '1080p · 60 FPS · 15 Мбит/с', bitrate: 15),
  ];

  @override
  void initState() {
    super.initState();
    _host = TextEditingController(text: widget.profile?.serverUrl ?? '');
    _sunshinePort = TextEditingController(text: '47990');
  }

  @override
  void dispose() {
    _host.dispose();
    _sunshinePort.dispose();
    super.dispose();
  }

  String _normalizedMoonlightHost() {
    final raw = _host.text.trim();
    if (raw.isEmpty) return '';
    final parsed = Uri.tryParse(raw.contains('://') ? raw : 'https://$raw');
    return parsed != null && parsed.host.isNotEmpty ? parsed.host : raw;
  }

  Future<void> _launchMoonlight() async {
    final host = _normalizedMoonlightHost();
    if (host.isEmpty) {
      _message('Сначала введи корректный адрес домашнего хоста.');
      return;
    }
    await Clipboard.setData(ClipboardData(text: host));
    setState(() => _busy = true);
    try {
      if (Platform.isAndroid) {
        const channel = MethodChannel('black_hydra/platform');
        await channel.invokeMethod<void>('launchMoonlight');
      } else {
        final message = await ConnectionService.launchMoonlight();
        if (mounted) _message('$message Адрес хоста скопирован в буфер обмена.');
      }
    } on PlatformException catch (error) {
      if (mounted) _message('${error.message ?? 'Не удалось открыть Moonlight.'} Адрес хоста уже скопирован.');
    } on Object catch (error) {
      if (mounted) _message('${error.toString()} Адрес хоста уже скопирован.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openSunshine() async {
    final raw = _host.text.trim();
    if (raw.isEmpty) {
      _message('Укажи адрес домашнего ПК.');
      return;
    }
    final parsed = Uri.tryParse(raw.contains('://') ? raw : 'https://$raw');
    if (parsed == null || parsed.host.isEmpty) {
      _message('Проверь адрес хоста.');
      return;
    }
    final port = int.tryParse(_sunshinePort.text.trim());
    if (port == null || port < 1 || port > 65535) {
      _message('Порт панели должен быть от 1 до 65535.');
      return;
    }
    final uri = Uri(scheme: 'https', host: parsed.host, port: port);
    try {
      String result;
      if (Platform.isAndroid) {
        await const MethodChannel('black_hydra/platform').invokeMethod<bool>(
          'openUrl',
          {'url': uri.toString()},
        );
        result = 'Панель открыта в браузере Android.';
      } else {
        result = await ConnectionService.openInSystemBrowser(uri);
      }
      if (mounted) _message('$result Проверь сертификат Sunshine перед продолжением.');
    } on Object catch (error) {
      if (mounted) _message(error.toString());
    }
  }

  Future<void> _copyHost() async {
    await Clipboard.setData(ClipboardData(text: _normalizedMoonlightHost()));
    _message('Адрес скопирован. Добавь его в Moonlight и выполни штатное PIN-сопряжение.');
  }

  void _message(String value) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(value)));
  }

  @override
  Widget build(BuildContext context) {
    final quality = _qualities[_quality];
    return Scaffold(
      appBar: AppBar(title: const Text('Игровой поток'), centerTitle: false),
      body: ListView(
        padding: const EdgeInsets.all(18),
        children: [
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              gradient: const LinearGradient(colors: [Color(0xFF2C1748), Color(0xFF17111F)]),
              border: Border.all(color: const Color(0xFF69409B)),
            ),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.sports_esports, color: Color(0xFFCE9BFF), size: 36),
                SizedBox(height: 10),
                Text('Sunshine + Moonlight', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w900)),
                SizedBox(height: 6),
                Text('Игровой видеопоток — отдельный протокол. Для реального стриминга Sunshine должен работать на домашнем ПК, Moonlight — на клиенте.'),
              ],
            ),
          ),
          const SizedBox(height: 18),
          TextField(
            controller: _host,
            decoration: const InputDecoration(
              labelText: 'Адрес домашнего хоста',
              hintText: '192.168.1.50 или remote.example.com',
              prefixIcon: Icon(Icons.computer),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _sunshinePort,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Порт веб-панели Sunshine',
              helperText: 'По умолчанию 47990. Игровые порты Moonlight настраиваются отдельно в Sunshine.',
              prefixIcon: Icon(Icons.settings_ethernet),
            ),
          ),
          const SizedBox(height: 16),
          Text('Профиль качества', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          ...List.generate(_qualities.length, (index) {
            final item = _qualities[index];
            return RadioListTile<int>(
              value: index,
              groupValue: _quality,
              onChanged: (value) => setState(() => _quality = value ?? 1),
              title: Text(item.name),
              subtitle: Text(item.details),
              activeColor: const Color(0xFFB36BFF),
              contentPadding: EdgeInsets.zero,
            );
          }),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Text('Подсказка для ручной настройки Moonlight: около ${quality.bitrate} Мбит/с. BLACK HYDRA не меняет битрейт в стороннем приложении автоматически.'),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _busy ? null : _launchMoonlight,
            icon: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.play_arrow),
            label: const Text('Открыть Moonlight'),
          ),
          const SizedBox(height: 9),
          OutlinedButton.icon(onPressed: _openSunshine, icon: const Icon(Icons.open_in_browser), label: const Text('Открыть панель Sunshine · 47990')),
          TextButton.icon(onPressed: _copyHost, icon: const Icon(Icons.copy), label: const Text('Скопировать адрес хоста')),
          const SizedBox(height: 8),
          Text(
            Platform.isAndroid
                ? 'Android: установи официальный Moonlight отдельно. BLACK HYDRA пытается открыть его через Android package intent. Если приложение не установлено, установи Moonlight из официального магазина.'
                : 'Windows/Linux: BLACK HYDRA запускает установленный Moonlight без подмены его протокола. Добавь IP хоста в Moonlight и подтверди PIN на домашнем ПК.',
            style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12),
          ),
        ],
      ),
    );
  }
}
