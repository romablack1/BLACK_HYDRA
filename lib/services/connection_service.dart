import 'dart:io';
import '../models/connection_profile.dart';

class PortCheckResult {
  const PortCheckResult({required this.open, required this.elapsed, this.error});
  final bool open;
  final Duration elapsed;
  final String? error;
}

class ConnectionService {
  static Future<PortCheckResult> checkPort(ConnectionProfile profile,
      {Duration timeout = const Duration(seconds: 5)}) async {
    final watch = Stopwatch()..start();
    Socket? socket;
    try {
      socket = await Socket.connect(profile.host, profile.port, timeout: timeout);
      watch.stop();
      return PortCheckResult(open: true, elapsed: watch.elapsed);
    } on Object catch (error) {
      watch.stop();
      return PortCheckResult(open: false, elapsed: watch.elapsed, error: error.toString());
    } finally {
      socket?.destroy();
    }
  }

  static Future<String> openInSystemBrowser(Uri uri) async {
    if (Platform.isWindows) {
      final candidates = <String>[];
      final local = Platform.environment['LOCALAPPDATA'];
      final programFiles = Platform.environment['ProgramFiles'];
      final programFilesX86 = Platform.environment['ProgramFiles(x86)'];
      if (local != null) {
        candidates.add('$local\\Microsoft\\Edge\\Application\\msedge.exe');
        candidates.add('$local\\Google\\Chrome\\Application\\chrome.exe');
      }
      if (programFiles != null) {
        candidates.add('$programFiles\\Microsoft\\Edge\\Application\\msedge.exe');
        candidates.add('$programFiles\\Google\\Chrome\\Application\\chrome.exe');
      }
      if (programFilesX86 != null) {
        candidates.add('$programFilesX86\\Microsoft\\Edge\\Application\\msedge.exe');
        candidates.add('$programFilesX86\\Google\\Chrome\\Application\\chrome.exe');
      }
      for (final candidate in candidates) {
        if (await File(candidate).exists()) {
          await Process.start(candidate, ['--app=${uri.toString()}'],
              mode: ProcessStartMode.detached);
          return 'Открыто в ${candidate.toLowerCase().contains('edge') ? 'Microsoft Edge' : 'Google Chrome'}.';
        }
      }
      await Process.start('explorer.exe', [uri.toString()],
          runInShell: false, mode: ProcessStartMode.detached);
      return 'Открыто в браузере Windows по умолчанию.';
    }

    if (Platform.isMacOS) {
      await Process.start('/usr/bin/open', [uri.toString()], mode: ProcessStartMode.detached, runInShell: false);
      return 'Открыто в браузере macOS по умолчанию.';
    }

    if (Platform.isLinux) {
      for (final binary in ['microsoft-edge', 'microsoft-edge-stable', 'google-chrome', 'chromium', 'chromium-browser']) {
        try {
          final result = await Process.run('which', [binary]);
          if (result.exitCode == 0) {
            await Process.start(binary, ['--app=${uri.toString()}'],
                mode: ProcessStartMode.detached);
            return 'Открыто в $binary.';
          }
        } on Object {
          // Try the next browser.
        }
      }
      await Process.start('xdg-open', [uri.toString()], mode: ProcessStartMode.detached);
      return 'Открыто в браузере Linux по умолчанию.';
    }

    throw UnsupportedError('Автоматический запуск браузера поддержан на Windows, macOS и Linux; на Android используется встроенный WebView.');
  }

  static Future<ProcessResult> runDockerCompose(String directory, {required bool start}) async {
    if (!Platform.isWindows && !Platform.isLinux && !Platform.isMacOS) {
      throw UnsupportedError('Docker Compose доступен на desktop-хостах Windows, Linux и macOS.');
    }
    final folder = Directory(directory.trim().isEmpty ? '.' : directory).absolute;
    final compose = File('${folder.path}${Platform.pathSeparator}docker-compose.yml');
    if (!await compose.exists()) {
      throw FileSystemException('Не найден docker-compose.yml', compose.path);
    }
    final envFile = File('${folder.path}${Platform.pathSeparator}.env');
    final installScript = File('${folder.path}${Platform.pathSeparator}scripts${Platform.pathSeparator}install.sh');
    if (start && !await envFile.exists()) {
      if (Platform.isLinux && await installScript.exists()) {
        return Process.run(
          'bash',
          [installScript.path],
          workingDirectory: folder.path,
          runInShell: false,
        );
      }
      throw StateError(
        'Первичная инициализация сервера ещё не выполнена: отсутствует .env. '
        'На CachyOS/Linux запусти scripts/install.sh из серверного комплекта. '
        'На macOS установи и запусти Docker Desktop, затем создай .env по документации серверного комплекта. '
        'На Windows сначала инициализируй стек в поддерживаемой Linux/WSL-среде.',
      );
    }
    final args = ['compose', '-f', compose.path, if (start) 'up' else 'down', if (start) '-d'];
    final dockerExecutable = Platform.isMacOS
        ? await _firstExistingExecutable(const <String>[
            '/Applications/Docker.app/Contents/Resources/bin/docker',
            '/opt/homebrew/bin/docker',
            '/usr/local/bin/docker',
          ], fallback: 'docker')
        : (Platform.isWindows ? 'docker.exe' : 'docker');
    return Process.run(
      dockerExecutable,
      args,
      workingDirectory: folder.path,
      runInShell: false,
    );
  }

  static Future<String> runScrcpy({
    required int maxSize,
    required int bitRateMbps,
    required int fps,
    String? ipAddress,
  }) async {
    if (!Platform.isWindows && !Platform.isLinux && !Platform.isMacOS) {
      throw UnsupportedError('scrcpy запускается на принимающем компьютере Windows/Linux/macOS.');
    }
    final args = <String>[
      '--max-size=$maxSize',
      '--video-bit-rate=${bitRateMbps}M',
      '--max-fps=$fps',
      if (ipAddress != null && ipAddress.trim().isNotEmpty) '--tcpip=${ipAddress.trim()}',
    ];
    final executable = Platform.isWindows
        ? 'scrcpy.exe'
        : (Platform.isMacOS
            ? await _firstExistingExecutable(const <String>[
                '/opt/homebrew/bin/scrcpy',
                '/usr/local/bin/scrcpy',
              ], fallback: 'scrcpy')
            : 'scrcpy');
    await Process.start(
      executable,
      args,
      mode: ProcessStartMode.detached,
      runInShell: false,
    );
    return 'scrcpy запущен. Окно зеркалирования работает отдельно; закрой его, чтобы завершить сеанс.';
  }

  static Future<String> _firstExistingExecutable(List<String> candidates, {required String fallback}) async {
    for (final candidate in candidates) {
      if (await File(candidate).exists()) return candidate;
    }
    return fallback;
  }

  static Future<String> launchMoonlight() async {
    if (Platform.isAndroid) {
      throw UnsupportedError('Для Android используйте приложение Moonlight. Откройте его вручную после установки.');
    }
    if (Platform.isMacOS) {
      try {
        await Process.start('/usr/bin/open', const ['-a', 'Moonlight'], mode: ProcessStartMode.detached, runInShell: false);
        return 'Moonlight запущен. Добавь адрес хоста и выполни PIN-сопряжение.';
      } on ProcessException catch (error) {
        return 'Moonlight не найден в Applications: ${error.message}';
      }
    }
    if (Platform.isWindows) {
      for (final binary in ['moonlight.exe', 'Moonlight.exe']) {
        try {
          final result = await Process.run('where.exe', [binary]);
          if (result.exitCode == 0) {
            final path = (result.stdout as String).split(RegExp(r'\r?\n')).first.trim();
            await Process.start(path, const [], mode: ProcessStartMode.detached);
            return 'Moonlight запущен. Добавь адрес хоста в Moonlight и выполни PIN-сопряжение.';
          }
        } on Object {
          // Try next candidate.
        }
      }
    } else if (Platform.isLinux) {
      try {
        final result = await Process.run('which', ['moonlight']);
        if (result.exitCode == 0) {
          await Process.start('moonlight', const [], mode: ProcessStartMode.detached);
          return 'Moonlight запущен. Добавь адрес хоста и выполни PIN-сопряжение.';
        }
      } on Object {
        // Fall through to a helpful message.
      }
    }
    return 'Moonlight не найден. Установи официальный клиент Moonlight и запусти его отдельно.';
  }
}
