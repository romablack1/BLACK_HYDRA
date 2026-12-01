import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/connection_service.dart';

class MirrorScreen extends StatefulWidget {
  const MirrorScreen({super.key});

  @override
  State<MirrorScreen> createState() => _MirrorScreenState();
}

class _MirrorScreenState extends State<MirrorScreen> {
  final _ip = TextEditingController();
  int _size = 1280;
  int _bitrate = 4;
  int _fps = 30;
  bool _busy = false;

  String get _command => [
        'scrcpy',
        if (_ip.text.trim().isNotEmpty) '--tcpip=${_ip.text.trim()}',
        '--max-size=$_size',
        '--video-bit-rate=${_bitrate}M',
        '--max-fps=$_fps',
      ].join(' ');

  @override
  void dispose() {
    _ip.dispose();
    super.dispose();
  }

  Future<void> _copyCommand() async {
    await Clipboard.setData(ClipboardData(text: _command));
    _message('Команда скопирована. Выполни её на компьютере, к которому подключён телефон через ADB.');
  }

  Future<void> _run() async {
    if (!Platform.isWindows && !Platform.isLinux && !Platform.isMacOS) {
      _message('Запусти scrcpy на Windows/Linux/macOS. На Android можно скопировать команду для принимающего ПК.');
      return;
    }
    setState(() => _busy = true);
    try {
      final message = await ConnectionService.runScrcpy(
        maxSize: _size,
        bitRateMbps: _bitrate,
        fps: _fps,
        ipAddress: _ip.text.trim().isEmpty ? null : _ip.text.trim(),
      );
      _message(message);
    } on ProcessException catch (error) {
      _message('Не найден scrcpy. Установи его с официального GitHub: ${error.message}');
    } on Object catch (error) {
      _message(error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _message(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Телефон → компьютер')),
      body: ListView(
        padding: const EdgeInsets.all(18),
        children: [
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.screen_share_outlined, size: 34, color: Color(0xFFBD83FF)),
                  SizedBox(height: 10),
                  Text('Зеркалирование через scrcpy', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
                  SizedBox(height: 6),
                  Text('Картинка телефона передаётся на компьютер. На компьютере должен быть установлен scrcpy и ADB; на телефоне нужно подтвердить USB debugging или подключить его по доверенной локальной сети.'),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _ip,
            decoration: const InputDecoration(
              labelText: 'IP телефона (необязательно)',
              hintText: '192.168.1.25',
              helperText: 'Оставь пустым для USB-подключения.',
              prefixIcon: Icon(Icons.wifi),
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 16),
          Text('Максимальный размер: $_size px'),
          Slider(
            value: _size.toDouble(), min: 640, max: 2560, divisions: 6,
            onChanged: (value) => setState(() => _size = value.round()),
          ),
          Text('Битрейт: $_bitrate Мбит/с'),
          Slider(
            value: _bitrate.toDouble(), min: 1, max: 16, divisions: 15,
            onChanged: (value) => setState(() => _bitrate = value.round()),
          ),
          Text('Частота кадров: $_fps FPS'),
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(value: 15, label: Text('15')),
              ButtonSegment(value: 30, label: Text('30')),
              ButtonSegment(value: 60, label: Text('60')),
            ],
            selected: {_fps},
            onSelectionChanged: (selection) => setState(() => _fps = selection.first),
          ),
          const SizedBox(height: 16),
          SelectableText(_command, style: const TextStyle(fontFamily: 'monospace')),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _busy ? null : _run,
            icon: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.play_arrow),
            label: Text(Platform.isAndroid ? 'Скопировать для ПК' : 'Запустить scrcpy'),
          ),
          OutlinedButton.icon(onPressed: _copyCommand, icon: const Icon(Icons.copy), label: const Text('Скопировать команду')),
          const SizedBox(height: 10),
          Text(
            'Параметры --max-size, --video-bit-rate и --max-fps поддерживаются scrcpy. Это зеркалирование телефона через ADB, а не удалённая трансляция через сервер BLACK HYDRA.',
            style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
