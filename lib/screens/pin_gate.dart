import 'package:flutter/material.dart';

import '../services/app_storage.dart';

class PinGateScreen extends StatefulWidget {
  const PinGateScreen({super.key, required this.storage, required this.onUnlocked});
  final AppStorage storage;
  final VoidCallback onUnlocked;

  @override
  State<PinGateScreen> createState() => _PinGateScreenState();
}

class _PinGateScreenState extends State<PinGateScreen> {
  final _pin = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false;
  bool _obscure = true;
  String? _error;

  bool get _isSetup => !widget.storage.hasPin;

  @override
  void dispose() {
    _pin.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_isSetup) {
        if (_pin.text.trim().length < 6) {
          throw ArgumentError('Используй минимум 6 символов.');
        }
        if (_pin.text != _confirm.text) {
          throw ArgumentError('PIN и подтверждение не совпадают.');
        }
        await widget.storage.createPin(_pin.text);
      } else {
        final ok = await widget.storage.unlock(_pin.text);
        if (!ok) throw ArgumentError('Неверный PIN или мастер-пароль.');
      }
      widget.onUnlocked();
    } on Object catch (error) {
      setState(() => _error = error.toString().replaceFirst('Invalid argument(s): ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isSetup = _isSetup;
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment.topCenter,
            radius: 1.15,
            colors: [Color(0xFF281344), Color(0xFF0A0A0F), Color(0xFF07070B)],
          ),
        ),
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 430),
              child: Card(
                color: const Color(0xFF14111D),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(26),
                  side: const BorderSide(color: Color(0xFF57328A)),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Image.asset('assets/brand/black_hydra_logo.png', height: 130, fit: BoxFit.contain),
                      const SizedBox(height: 8),
                      Text(isSetup ? 'Создай защиту приложения' : 'Хранилище заблокировано',
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
                      const SizedBox(height: 8),
                      Text(
                        isSetup
                            ? 'Мастер-пароль шифрует сохранённые токены профилей на этом устройстве.'
                            : 'Введи мастер-пароль, чтобы открыть профили и зашифрованные секреты.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.white.withValues(alpha: .64)),
                      ),
                      const SizedBox(height: 22),
                      TextField(
                        controller: _pin,
                        obscureText: _obscure,
                        autofocus: true,
                        onSubmitted: (_) => isSetup ? null : _submit(),
                        decoration: InputDecoration(
                          labelText: isSetup ? 'Мастер-пароль (от 6 символов)' : 'Мастер-пароль',
                          prefixIcon: const Icon(Icons.lock_outline),
                          suffixIcon: IconButton(
                            onPressed: () => setState(() => _obscure = !_obscure),
                            icon: Icon(_obscure ? Icons.visibility : Icons.visibility_off),
                          ),
                        ),
                      ),
                      if (isSetup) ...[
                        const SizedBox(height: 12),
                        TextField(
                          controller: _confirm,
                          obscureText: _obscure,
                          onSubmitted: (_) => _submit(),
                          decoration: const InputDecoration(
                            labelText: 'Повтори мастер-пароль',
                            prefixIcon: Icon(Icons.verified_user_outlined),
                          ),
                        ),
                      ],
                      if (_error != null) ...[
                        const SizedBox(height: 12),
                        Text(_error!, style: const TextStyle(color: Colors.redAccent)),
                      ],
                      const SizedBox(height: 20),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: _busy ? null : _submit,
                          icon: _busy
                              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                              : Icon(isSetup ? Icons.shield_outlined : Icons.lock_open),
                          label: Text(isSetup ? 'Создать хранилище' : 'Разблокировать'),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        'Локальная блокировка не заменяет авторизацию Guacamole и HTTPS на сервере.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 11, color: Colors.white.withValues(alpha: .45)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
