import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'host_platform_bridge.dart';

/// Collects non-privileged host metrics. The network indicator is a reachability
/// check to Cloudflare's HTTPS endpoint; it does not claim that a VPN is active.
class HydraHostTelemetryCollector {
  int? _previousCpuTotal;
  int? _previousCpuIdle;

  Future<Map<String, Object?>> collect() async {
    double? cpuPercent;
    double? ramUsedGb;
    double? ramFreeGb;
    double? cpuTemperatureC;
    int? batteryPercent;
    double? batteryTemperatureC;

    try {
      if (Platform.isLinux) {
        final metrics = await _collectLinux();
        cpuPercent = metrics['cpuPercent'] as double?;
        ramUsedGb = metrics['ramUsedGb'] as double?;
        ramFreeGb = metrics['ramFreeGb'] as double?;
        cpuTemperatureC = metrics['cpuTemperatureC'] as double?;
      } else if (Platform.isWindows) {
        final metrics = await _collectWindows();
        cpuPercent = metrics['cpuPercent'] as double?;
        ramUsedGb = metrics['ramUsedGb'] as double?;
        ramFreeGb = metrics['ramFreeGb'] as double?;
      } else if (Platform.isMacOS) {
        final metrics = await _collectMacOS();
        cpuPercent = metrics['cpuPercent'] as double?;
        ramUsedGb = metrics['ramUsedGb'] as double?;
        ramFreeGb = metrics['ramFreeGb'] as double?;
      } else if (Platform.isAndroid) {
        final metrics = await HostPlatformBridge.getAndroidTelemetry();
        ramUsedGb = (metrics['ramUsedGb'] as num?)?.toDouble();
        ramFreeGb = (metrics['ramFreeGb'] as num?)?.toDouble();
        batteryPercent = (metrics['batteryPercent'] as num?)?.toInt();
        batteryTemperatureC = (metrics['batteryTemperatureC'] as num?)?.toDouble();
      }
    } on Object {
      // Host telemetry is best-effort; a missing sensor must not stop the node.
    }

    final channelOnline = await _checkNetworkChannel();
    return <String, Object?>{
      'cpuPercent': cpuPercent,
      'ramUsedGb': ramUsedGb,
      'ramFreeGb': ramFreeGb,
      'cpuTemperatureC': cpuTemperatureC,
      'batteryPercent': batteryPercent,
      'batteryTemperatureC': batteryTemperatureC,
      'channelOnline': channelOnline,
      'metricsAt': DateTime.now().toUtc().toIso8601String(),
    };
  }

  Future<Map<String, Object?>> _collectLinux() async {
    final cpuLine = (await File('/proc/stat').readAsLines()).firstWhere(
      (line) => line.startsWith('cpu '),
      orElse: () => '',
    );
    double? cpuPercent;
    if (cpuLine.isNotEmpty) {
      final values = cpuLine.trim().split(RegExp(r'\s+')).skip(1).map(int.tryParse).whereType<int>().toList();
      if (values.length >= 4) {
        final total = values.fold<int>(0, (sum, value) => sum + value);
        final idle = values[3] + (values.length > 4 ? values[4] : 0);
        final oldTotal = _previousCpuTotal;
        final oldIdle = _previousCpuIdle;
        if (oldTotal != null && oldIdle != null && total > oldTotal) {
          final totalDelta = total - oldTotal;
          final idleDelta = idle - oldIdle;
          cpuPercent = ((totalDelta - idleDelta) * 100 / totalDelta).clamp(0, 100).toDouble();
        }
        _previousCpuTotal = total;
        _previousCpuIdle = idle;
      }
    }

    final memInfo = await File('/proc/meminfo').readAsLines();
    final values = <String, int>{};
    for (final line in memInfo) {
      final match = RegExp(r'^([A-Za-z_]+):\s+(\d+)\s+kB').firstMatch(line);
      if (match != null) values[match.group(1)!] = int.parse(match.group(2)!);
    }
    final totalKb = values['MemTotal'] ?? 0;
    final availableKb = values['MemAvailable'] ??
        ((values['MemFree'] ?? 0) + (values['Buffers'] ?? 0) + (values['Cached'] ?? 0));
    final usedKb = (totalKb - availableKb).clamp(0, totalKb);

    final temperatures = await _readLinuxTemperatures();
    return <String, Object?>{
      'cpuPercent': cpuPercent,
      'ramUsedGb': usedKb / 1024 / 1024,
      'ramFreeGb': availableKb / 1024 / 1024,
      'cpuTemperatureC': temperatures.isEmpty ? null : temperatures.reduce((a, b) => a > b ? a : b),
    };
  }

  Future<List<double>> _readLinuxTemperatures() async {
    final values = <double>[];

    Future<void> readTemperatureFile(File file) async {
      try {
        final raw = (await file.readAsString()).trim();
        final milliDegrees = double.tryParse(raw);
        if (milliDegrees == null) return;
        final celsius = milliDegrees.abs() > 200 ? milliDegrees / 1000 : milliDegrees;
        if (celsius >= -20 && celsius <= 130) values.add(celsius);
      } on Object {
        // Missing or restricted thermal nodes are non-fatal.
      }
    }

    bool isCpuSensor(String name) {
      final lower = name.toLowerCase();
      return lower.contains('cpu') ||
          lower.contains('coretemp') ||
          lower.contains('k10temp') ||
          lower.contains('zenpower') ||
          lower.contains('x86_pkg') ||
          lower.contains('package') ||
          lower.contains('acpitz');
    }

    // Read only recognized CPU/package sensors. Avoid presenting GPU, NVMe,
    // motherboard or ambient temperature as CPU temperature.
    final hwmonRoot = Directory('/sys/class/hwmon');
    if (await hwmonRoot.exists()) {
      try {
        await for (final entity in hwmonRoot.list(followLinks: true)) {
          if (entity is! Directory) continue;
          try {
            final sensorName = (await File('${entity.path}/name').readAsString()).trim();
            if (!isCpuSensor(sensorName)) continue;
            await for (final child in entity.list(followLinks: true)) {
              if (child is File && RegExp(r'temp\d+_input$').hasMatch(child.path)) {
                await readTemperatureFile(child);
              }
            }
          } on Object {
            // Individual hwmon devices may disappear while the system sleeps.
          }
        }
      } on Object {
        // hwmon may be unavailable in containers or restricted environments.
      }
    }

    final thermalRoot = Directory('/sys/class/thermal');
    if (await thermalRoot.exists()) {
      try {
        await for (final entity in thermalRoot.list(followLinks: true)) {
          if (entity is! Directory || !RegExp(r'thermal_zone\d+$').hasMatch(entity.path)) continue;
          try {
            final type = (await File('${entity.path}/type').readAsString()).trim();
            if (isCpuSensor(type)) await readTemperatureFile(File('${entity.path}/temp'));
          } on Object {
            // A thermal zone without readable metadata is intentionally skipped.
          }
        }
      } on Object {
        // Thermal zones are optional.
      }
    }
    return values;
  }

  Future<Map<String, Object?>> _collectWindows() async {
    const script = r'''
$ErrorActionPreference = 'Stop'
$cpu = (Get-CimInstance Win32_Processor | Measure-Object -Property LoadPercentage -Average).Average
$os = Get-CimInstance Win32_OperatingSystem
[pscustomobject]@{
  cpuPercent = if ($null -eq $cpu) { $null } else { [double]$cpu }
  totalKb = [double]$os.TotalVisibleMemorySize
  freeKb = [double]$os.FreePhysicalMemory
} | ConvertTo-Json -Compress
''';
    final encoded = base64Encode(script.codeUnits.expand((unit) => [unit & 0xff, (unit >> 8) & 0xff]).toList());
    final result = await Process.run(
      'powershell.exe',
      <String>['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', encoded],
      runInShell: false,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    ).timeout(const Duration(seconds: 5));
    if (result.exitCode != 0) throw ProcessException('powershell.exe', const [], result.stderr.toString());
    final decoded = jsonDecode(result.stdout.toString().trim());
    if (decoded is! Map) throw const FormatException('PowerShell telemetry JSON is invalid.');
    final totalKb = (decoded['totalKb'] as num?)?.toDouble() ?? 0;
    final freeKb = (decoded['freeKb'] as num?)?.toDouble() ?? 0;
    final cpu = (decoded['cpuPercent'] as num?)?.toDouble();
    return <String, Object?>{
      'cpuPercent': cpu,
      'ramUsedGb': ((totalKb - freeKb).clamp(0, totalKb)) / 1024 / 1024,
      'ramFreeGb': freeKb / 1024 / 1024,
    };
  }

  Future<Map<String, Object?>> _collectMacOS() async {
    double? cpuPercent;
    double? ramUsedGb;
    double? ramFreeGb;

    try {
      final result = await Process.run(
        '/bin/ps',
        const ['-A', '-o', '%cpu'],
        runInShell: false,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(const Duration(seconds: 5));
      if (result.exitCode == 0) {
        final values = result.stdout
            .toString()
            .split(RegExp(r'\s+'))
            .skip(1)
            .map((value) => double.tryParse(value.trim()))
            .whereType<double>();
        final sum = values.fold<double>(0, (total, value) => total + value);
        final processors = Platform.numberOfProcessors.clamp(1, 1024);
        cpuPercent = (sum / processors).clamp(0, 100).toDouble();
      }
    } on Object {
      // CPU sampling is best-effort; do not interrupt the host node.
    }

    try {
      final statResult = await Process.run(
        '/usr/bin/vm_stat',
        const <String>[],
        runInShell: false,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(const Duration(seconds: 5));
      final sizeResult = await Process.run(
        '/usr/sbin/sysctl',
        const ['-n', 'hw.memsize'],
        runInShell: false,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(const Duration(seconds: 5));
      if (statResult.exitCode == 0 && sizeResult.exitCode == 0) {
        final totalBytes = int.tryParse(sizeResult.stdout.toString().trim());
        final statText = statResult.stdout.toString();
        final pageMatch = RegExp(r'page size of (\d+) bytes').firstMatch(statText);
        final pageSize = int.tryParse(pageMatch?.group(1) ?? '') ?? 4096;
        final pageCounts = <String, int>{};
        for (final line in const LineSplitter().convert(statText)) {
          final match = RegExp(r'^Pages ([A-Za-z ]+):\s*([0-9,]+)\.?$').firstMatch(line.trim());
          if (match == null) continue;
          pageCounts[match.group(1)!.trim()] = int.tryParse(match.group(2)!.replaceAll(',', '')) ?? 0;
        }
        if (totalBytes != null && totalBytes > 0) {
          final availablePages = (pageCounts['free'] ?? 0) +
              (pageCounts['inactive'] ?? 0) +
              (pageCounts['speculative'] ?? 0) +
              (pageCounts['purgeable'] ?? 0);
          final freeBytes = (availablePages * pageSize).clamp(0, totalBytes);
          final usedBytes = totalBytes - freeBytes;
          ramFreeGb = freeBytes / 1024 / 1024 / 1024;
          ramUsedGb = usedBytes / 1024 / 1024 / 1024;
        }
      }
    } on Object {
      // vm_stat/sysctl may be unavailable in unusual sandboxed deployments.
    }

    return <String, Object?>{
      'cpuPercent': cpuPercent,
      'ramUsedGb': ramUsedGb,
      'ramFreeGb': ramFreeGb,
    };
  }

  Future<bool> _checkNetworkChannel() async {
    Socket? socket;
    try {
      socket = await Socket.connect(
        '1.1.1.1',
        443,
        timeout: const Duration(milliseconds: 1500),
      );
      return true;
    } on Object {
      return false;
    } finally {
      socket?.destroy();
    }
  }
}
