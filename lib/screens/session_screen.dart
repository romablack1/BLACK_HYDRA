import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../models/connection_profile.dart';
import '../services/connection_service.dart';
import '../services/host_platform_bridge.dart';
import '../widgets/keyboard_panel.dart';

class SessionScreen extends StatefulWidget {
  const SessionScreen({super.key, required this.profile, this.token});
  final ConnectionProfile profile;
  final String? token;

  @override
  State<SessionScreen> createState() => _SessionScreenState();
}

class _SessionScreenState extends State<SessionScreen> {
  WebViewController? _webView;
  bool _loading = true;
  bool _keyboardOpen = false;
  bool _landscape = false;
  String? _webError;
  final Set<String> _latched = <String>{};
  Offset _buttonOffset = const Offset(14, 14);

  bool get _hasEmbeddedWebView => defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS || defaultTargetPlatform == TargetPlatform.macOS;

  @override
  void initState() {
    super.initState();
    if (_hasEmbeddedWebView) {
      if (HostPlatformBridge.supportsKeepScreenOn) {
        unawaited(HostPlatformBridge.setKeepScreenOn(true));
      }
      unawaited(_initializeWebView());
    }
  }

  Future<void> _initializeWebView() async {
    final controller = WebViewController();
    _webView = controller;
    try {
      await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      await controller.setBackgroundColor(const Color(0xFF090711));
      await controller.setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            if (mounted) setState(() { _loading = true; _webError = null; });
          },
          onPageFinished: (_) {
            if (mounted) setState(() => _loading = false);
          },
          onWebResourceError: (error) {
            if (mounted && error.isForMainFrame == true) {
              setState(() {
                _loading = false;
                _webError = error.description;
              });
            }
          },
          onNavigationRequest: (request) {
            final uri = Uri.tryParse(request.url);
            if (uri == null || !{'https', 'http'}.contains(uri.scheme)) {
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          },
        ),
      );
      await controller.enableZoom(true);
      await controller.loadRequest(widget.profile.guacamoleUri(token: widget.token));
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _webError = error.toString();
        });
      }
    }
  }

  @override
  void dispose() {
    SystemChrome.setPreferredOrientations(const <DeviceOrientation>[]);
    if (HostPlatformBridge.supportsKeepScreenOn) {
      unawaited(HostPlatformBridge.setKeepScreenOn(false));
    }
    super.dispose();
  }

  Future<void> _toggleOrientation() async {
    if (!Platform.isAndroid && !Platform.isIOS) {
      _showMessage('Принудительный поворот доступен на мобильных устройствах. На ПК измени ориентацию окна/монитора.');
      return;
    }
    _landscape = !_landscape;
    await SystemChrome.setPreferredOrientations(
      _landscape
          ? const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
          : const [DeviceOrientation.portraitUp],
    );
  }

  Future<void> _goBack() async {
    final controller = _webView;
    if (controller != null && await controller.canGoBack()) {
      await controller.goBack();
    } else if (mounted) {
      Navigator.pop(context);
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Map<String, bool> _modifierFlags(Set<String> mods) => {
        'ctrlKey': mods.contains('Ctrl'),
        'altKey': mods.contains('Alt'),
        'shiftKey': mods.contains('Shift'),
        'metaKey': mods.contains('Win'),
      };

  Future<void> _dispatchKey(VirtualKey key, bool pressed, Set<String> mods) async {
    final controller = _webView;
    if (controller == null) return;
    final flags = _modifierFlags(mods);
    final script = '''
      (() => {
        const type = ${jsonEncode(pressed ? 'keydown' : 'keyup')};
        const key = ${jsonEncode(key.keyValue)};
        const code = ${jsonEncode(key.code)};
        const keyCode = ${key.keyCode};
        const event = new KeyboardEvent(type, {
          key, code, bubbles: true, cancelable: true, composed: true,
          ctrlKey: ${flags['ctrlKey']}, altKey: ${flags['altKey']},
          shiftKey: ${flags['shiftKey']}, metaKey: ${flags['metaKey']}
        });
        try { Object.defineProperty(event, 'keyCode', {get: () => keyCode}); } catch (_) {}
        try { Object.defineProperty(event, 'which', {get: () => keyCode}); } catch (_) {}
        const target = document.querySelector('.guac-display')
          || document.querySelector('#display')
          || document.querySelector('.client-display')
          || (document.activeElement && document.activeElement !== document.body ? document.activeElement : null)
          || document.body;
        if (target && typeof target.focus === 'function') target.focus({preventScroll: true});
        target.dispatchEvent(event);
      })();
    ''';
    try {
      await controller.runJavaScript(script);
    } on Object catch (error) {
      _showMessage('Не удалось отправить клавишу: $error');
    }
  }

  Future<void> _onVirtualKey(VirtualKey key) async {
    if (key.modifier) {
      setState(() {
        if (_latched.contains(key.label)) {
          _latched.remove(key.label);
        } else {
          _latched.add(key.label);
        }
      });
      return;
    }

    final modifiers = Set<String>.from(_latched);
    final modifierKeys = <VirtualKey>[
      if (modifiers.contains('Ctrl')) const VirtualKey(label: 'Ctrl', keyValue: 'Control', code: 'ControlLeft', keyCode: 17),
      if (modifiers.contains('Alt')) const VirtualKey(label: 'Alt', keyValue: 'Alt', code: 'AltLeft', keyCode: 18),
      if (modifiers.contains('Shift')) const VirtualKey(label: 'Shift', keyValue: 'Shift', code: 'ShiftLeft', keyCode: 16),
      if (modifiers.contains('Win')) const VirtualKey(label: 'Win', keyValue: 'Meta', code: 'MetaLeft', keyCode: 91),
    ];
    final activeModifiers = <String>{};
    for (final modifier in modifierKeys) {
      await _dispatchKey(modifier, true, activeModifiers);
      activeModifiers.add(modifier.label);
    }
    await _dispatchKey(key, true, activeModifiers);
    await _dispatchKey(key, false, activeModifiers);
    for (final modifier in modifierKeys.reversed) {
      await _dispatchKey(modifier, false, activeModifiers);
      activeModifiers.remove(modifier.label);
    }
    if (mounted) setState(_latched.clear);
  }

  Future<void> _sendText(String text) async {
    final controller = _webView;
    if (controller == null || text.isEmpty) return;
    final escaped = jsonEncode(text);
    final script = '''
      (() => {
        const value = $escaped;
        const target = document.querySelector('.guac-display')
          || document.querySelector('#display')
          || document.querySelector('.client-display')
          || (document.activeElement && document.activeElement !== document.body ? document.activeElement : null)
          || document.body;
        if (target && typeof target.focus === 'function') target.focus({preventScroll: true});
        for (const character of value) {
          const cp = character.codePointAt(0);
          const keyCode = cp <= 0xFFFF ? cp : 0;
          const keyDown = new KeyboardEvent('keydown', {
            key: character, code: '', bubbles: true, cancelable: true, composed: true
          });
          try { Object.defineProperty(keyDown, 'keyCode', {get: () => keyCode}); } catch (_) {}
          try { Object.defineProperty(keyDown, 'which', {get: () => keyCode}); } catch (_) {}
          target.dispatchEvent(keyDown);
          const keyUp = new KeyboardEvent('keyup', {
            key: character, code: '', bubbles: true, cancelable: true, composed: true
          });
          try { Object.defineProperty(keyUp, 'keyCode', {get: () => keyCode}); } catch (_) {}
          try { Object.defineProperty(keyUp, 'which', {get: () => keyCode}); } catch (_) {}
          target.dispatchEvent(keyUp);
        }
      })();
    ''';
    try {
      await controller.runJavaScript(script);
    } on Object catch (error) {
      _showMessage('Не удалось отправить текст: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_hasEmbeddedWebView) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.profile.name)),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.open_in_browser, size: 64, color: Color(0xFFB36BFF)),
                  const SizedBox(height: 14),
                  const Text('Guacamole откроется в браузере',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 10),
                  SelectableText(widget.profile.guacamoleUri(token: widget.token).toString()),
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    onPressed: () async {
                      try {
                        final result = await ConnectionService.openInSystemBrowser(
                          widget.profile.guacamoleUri(token: widget.token),
                        );
                        if (mounted) _showMessage(result);
                      } on Object catch (error) {
                        if (mounted) _showMessage(error.toString());
                      }
                    },
                    icon: const Icon(Icons.open_in_new),
                    label: const Text('Открыть удалённый рабочий стол'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: const Color(0xFF050507),
      body: Stack(
        children: [
          Positioned.fill(
            child: _webView == null
                ? const Center(child: CircularProgressIndicator())
                : WebViewWidget(controller: _webView!),
          ),
          if (_loading)
            const Positioned(top: 0, left: 0, right: 0, child: LinearProgressIndicator(minHeight: 2)),
          if (_webError != null)
            Positioned(
              top: 50,
              left: 12,
              right: 12,
              child: Material(
                color: const Color(0xFF361B28),
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text('Ошибка загрузки: $_webError', style: const TextStyle(color: Colors.white)),
                ),
              ),
            ),
          Positioned(
            top: MediaQuery.of(context).padding.top + 6,
            left: 10,
            child: _sessionAction(Icons.arrow_back, 'Назад', _goBack),
          ),
          Positioned(
            top: MediaQuery.of(context).padding.top + 6,
            right: 10,
            child: _sessionAction(Icons.screen_rotation, 'Повернуть', _toggleOrientation),
          ),
          if (_keyboardOpen)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: KeyboardPanel(
                latchedModifiers: _latched,
                onKey: _onVirtualKey,
                onSendText: _sendText,
                onClose: () => setState(() { _keyboardOpen = false; _latched.clear(); }),
              ),
            ),
          if (!_keyboardOpen)
            Positioned(
              left: _buttonOffset.dx,
              bottom: _buttonOffset.dy + MediaQuery.of(context).padding.bottom,
              child: GestureDetector(
                onPanUpdate: (details) {
                  final size = MediaQuery.of(context).size;
                  setState(() {
                    _buttonOffset = Offset(
                      (_buttonOffset.dx + details.delta.dx).clamp(0, size.width - 72).toDouble(),
                      (_buttonOffset.dy - details.delta.dy).clamp(8, size.height - 100).toDouble(),
                    );
                  });
                },
                child: Material(
                  color: const Color(0xCC7B2CBF),
                  shape: const CircleBorder(),
                  elevation: 12,
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () => setState(() => _keyboardOpen = true),
                    child: const SizedBox(
                      width: 58,
                      height: 58,
                      child: Icon(Icons.keyboard_alt_outlined, color: Colors.white, size: 26),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _sessionAction(IconData icon, String tooltip, VoidCallback action) {
    return Material(
      color: const Color(0xAA171020),
      shape: const CircleBorder(),
      child: IconButton(tooltip: tooltip, onPressed: action, icon: Icon(icon, color: Colors.white)),
    );
  }
}
