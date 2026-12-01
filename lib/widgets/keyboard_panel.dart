import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

@immutable
class VirtualKey {
  const VirtualKey({
    required this.label,
    required this.keyValue,
    required this.code,
    required this.keyCode,
    this.modifier = false,
  });

  final String label;
  final String keyValue;
  final String code;
  final int keyCode;
  final bool modifier;
}

/// Remote modifier/navigation bar + the phone's native text keyboard.
/// No custom alphabet keyboard is rendered: the TextField invokes the platform
/// IME (Gboard, iOS keyboard, etc.) just like a terminal app such as Termux.
class KeyboardPanel extends StatefulWidget {
  const KeyboardPanel({
    super.key,
    required this.latchedModifiers,
    required this.onKey,
    required this.onSendText,
    required this.onClose,
    this.autoFocus = false,
  });

  final Set<String> latchedModifiers;
  final Future<void> Function(VirtualKey) onKey;
  final Future<void> Function(String) onSendText;
  final VoidCallback onClose;
  final bool autoFocus;

  static const _specialKeys = <VirtualKey>[
    VirtualKey(label: 'Esc', keyValue: 'Escape', code: 'Escape', keyCode: 27),
    VirtualKey(label: 'Tab', keyValue: 'Tab', code: 'Tab', keyCode: 9),
    VirtualKey(label: 'Ctrl', keyValue: 'Ctrl', code: 'ControlLeft', keyCode: 17, modifier: true),
    VirtualKey(label: 'Alt', keyValue: 'Alt', code: 'AltLeft', keyCode: 18, modifier: true),
    VirtualKey(label: 'Shift', keyValue: 'Shift', code: 'ShiftLeft', keyCode: 16, modifier: true),
    VirtualKey(label: 'Win', keyValue: 'Meta', code: 'MetaLeft', keyCode: 91, modifier: true),
    VirtualKey(label: '←', keyValue: 'ArrowLeft', code: 'ArrowLeft', keyCode: 37),
    VirtualKey(label: '↑', keyValue: 'ArrowUp', code: 'ArrowUp', keyCode: 38),
    VirtualKey(label: '↓', keyValue: 'ArrowDown', code: 'ArrowDown', keyCode: 40),
    VirtualKey(label: '→', keyValue: 'ArrowRight', code: 'ArrowRight', keyCode: 39),
    VirtualKey(label: 'Home', keyValue: 'Home', code: 'Home', keyCode: 36),
    VirtualKey(label: 'End', keyValue: 'End', code: 'End', keyCode: 35),
    VirtualKey(label: 'PgUp', keyValue: 'PageUp', code: 'PageUp', keyCode: 33),
    VirtualKey(label: 'PgDn', keyValue: 'PageDown', code: 'PageDown', keyCode: 34),
    VirtualKey(label: 'Ins', keyValue: 'Insert', code: 'Insert', keyCode: 45),
    VirtualKey(label: 'Del', keyValue: 'Delete', code: 'Delete', keyCode: 46),
    VirtualKey(label: '~', keyValue: '~', code: 'Backquote', keyCode: 192),
    VirtualKey(label: '|', keyValue: '|', code: 'Backslash', keyCode: 220),
    VirtualKey(label: r'\', keyValue: r'\', code: 'Backslash', keyCode: 220),
    VirtualKey(label: '`', keyValue: '`', code: 'Backquote', keyCode: 192),
    VirtualKey(label: 'Enter', keyValue: 'Enter', code: 'Enter', keyCode: 13),
    VirtualKey(label: '⌫', keyValue: 'Backspace', code: 'Backspace', keyCode: 8),
  ];

  static const _functionKeys = <VirtualKey>[
    VirtualKey(label: 'F1', keyValue: 'F1', code: 'F1', keyCode: 112),
    VirtualKey(label: 'F2', keyValue: 'F2', code: 'F2', keyCode: 113),
    VirtualKey(label: 'F3', keyValue: 'F3', code: 'F3', keyCode: 114),
    VirtualKey(label: 'F4', keyValue: 'F4', code: 'F4', keyCode: 115),
    VirtualKey(label: 'F5', keyValue: 'F5', code: 'F5', keyCode: 116),
    VirtualKey(label: 'F6', keyValue: 'F6', code: 'F6', keyCode: 117),
    VirtualKey(label: 'F7', keyValue: 'F7', code: 'F7', keyCode: 118),
    VirtualKey(label: 'F8', keyValue: 'F8', code: 'F8', keyCode: 119),
    VirtualKey(label: 'F9', keyValue: 'F9', code: 'F9', keyCode: 120),
    VirtualKey(label: 'F10', keyValue: 'F10', code: 'F10', keyCode: 121),
    VirtualKey(label: 'F11', keyValue: 'F11', code: 'F11', keyCode: 122),
    VirtualKey(label: 'F12', keyValue: 'F12', code: 'F12', keyCode: 123),
  ];

  @override
  State<KeyboardPanel> createState() => _KeyboardPanelState();
}

class _KeyboardPanelState extends State<KeyboardPanel> {
  final TextEditingController _textController = TextEditingController();
  final FocusNode _textFocus = FocusNode();
  bool _showFunctionKeys = false;
  bool _sendingText = false;

  @override
  void initState() {
    super.initState();
    if (widget.autoFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showNativeKeyboard();
      });
    }
  }

  @override
  void dispose() {
    _textController.dispose();
    _textFocus.dispose();
    super.dispose();
  }

  void _showNativeKeyboard() {
    _textFocus.requestFocus();
    // The TextField owns a real platform TextInput connection. This explicit
    // call is useful on mobile when the focus was acquired programmatically.
    unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.show'));
  }

  Future<void> _sendText() async {
    final text = _textController.text;
    if (text.isEmpty || _sendingText) return;
    _sendingText = true;
    try {
      await widget.onSendText(text);
      if (mounted && _textController.text == text) _textController.clear();
    } finally {
      _sendingText = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xF2171220),
      elevation: 18,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 7, 8, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text('ПК-КЛАВИАТУРА · NATIVE INPUT',
                        style: TextStyle(fontSize: 10, letterSpacing: 1, fontWeight: FontWeight.w800)),
                  ),
                  TextButton.icon(
                    onPressed: () => setState(() => _showFunctionKeys = !_showFunctionKeys),
                    icon: const Icon(Icons.keyboard, size: 16),
                    label: Text(_showFunctionKeys ? 'F1–F12 ▲' : 'F1–F12 ▼', style: const TextStyle(fontSize: 11)),
                  ),
                  IconButton(
                    tooltip: 'Свернуть клавиатуру',
                    onPressed: widget.onClose,
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.keyboard_hide, size: 19),
                  ),
                ],
              ),
              _keyRow(KeyboardPanel._specialKeys),
              if (_showFunctionKeys) _keyRow(KeyboardPanel._functionKeys),
              const SizedBox(height: 7),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _textController,
                      focusNode: _textFocus,
                      minLines: 1,
                      maxLines: 2,
                      autocorrect: false,
                      enableSuggestions: false,
                      textInputAction: TextInputAction.send,
                      onTap: _showNativeKeyboard,
                      onChanged: (value) {
                        // A single native-IME character is the next key press
                        // after Ctrl/Alt was latched, just like Termux extras.
                        if (!_sendingText && widget.latchedModifiers.isNotEmpty && value.runes.length == 1) {
                          unawaited(_sendText());
                        }
                      },
                      onSubmitted: (_) => unawaited(_sendText()),
                      decoration: const InputDecoration(
                        hintText: 'Нажми здесь — откроется клавиатура телефона',
                        isDense: true,
                        prefixIcon: Icon(Icons.keyboard_alt_outlined, size: 18),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton.filled(
                    tooltip: 'Отправить текст на ПК',
                    onPressed: () => unawaited(_sendText()),
                    icon: const Icon(Icons.send),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  widget.latchedModifiers.isEmpty
                      ? 'Модификаторы залипают до следующего нажатия.'
                      : 'Активно: ${widget.latchedModifiers.join(' + ')} · следующее нажатие завершит сочетание.',
                  style: TextStyle(fontSize: 10, color: Colors.white.withValues(alpha: .64)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _keyRow(List<VirtualKey> keys) {
    return SizedBox(
      height: 38,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: keys.map((key) {
            final active = widget.latchedModifiers.contains(key.label);
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Material(
                color: active ? const Color(0xFF8A2BE2) : const Color(0xFF292133),
                borderRadius: BorderRadius.circular(7),
                child: InkWell(
                  borderRadius: BorderRadius.circular(7),
                  onTap: () async {
                    await widget.onKey(key);
                    if (mounted) setState(() {});
                  },
                  child: Container(
                    constraints: const BoxConstraints(minWidth: 38, minHeight: 34),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    alignment: Alignment.center,
                    child: Text(key.label, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                  ),
                ),
              ),
            );
          }).toList(growable: false),
        ),
      ),
    );
  }
}
