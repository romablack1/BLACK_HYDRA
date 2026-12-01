import 'package:flutter/foundation.dart';

@immutable
class ConnectionProfile {
  const ConnectionProfile({
    required this.id,
    required this.name,
    required this.serverUrl,
    required this.port,
    this.guacPath = '/guacamole/',
    this.useHttps = true,
    this.forwardTokenAsQuery = false,
  });

  final String id;
  final String name;
  final String serverUrl;
  final int port;
  final String guacPath;
  final bool useHttps;
  final bool forwardTokenAsQuery;

  Uri get baseUri {
    final raw = serverUrl.trim();
    final normalized = raw.contains('://')
        ? raw
        : '${useHttps ? 'https' : 'http'}://$raw';
    final parsed = Uri.parse(normalized);
    if (!parsed.hasAuthority || parsed.host.isEmpty) {
      throw FormatException('Укажи корректный адрес сервера: $serverUrl');
    }
    if (parsed.userInfo.isNotEmpty) {
      throw const FormatException('Логин и пароль нельзя помещать в URL.');
    }
    return parsed.replace(port: port);
  }

  String get host => baseUri.host;

  Uri guacamoleUri({String? token}) {
    final path = guacPath.startsWith('/') ? guacPath : '/$guacPath';
    final normalizedPath = path.endsWith('/') ? path : '$path/';
    final query = <String, String>{};
    if (forwardTokenAsQuery && token != null && token.trim().isNotEmpty) {
      query['token'] = token.trim();
    }
    return baseUri.replace(
      path: normalizedPath,
      queryParameters: query.isEmpty ? null : query,
      fragment: '',
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'serverUrl': serverUrl,
        'port': port,
        'guacPath': guacPath,
        'useHttps': useHttps,
        'forwardTokenAsQuery': forwardTokenAsQuery,
      };

  factory ConnectionProfile.fromJson(Map<String, dynamic> json) {
    return ConnectionProfile(
      id: json['id'] as String,
      name: json['name'] as String? ?? 'Домашний ПК',
      serverUrl: json['serverUrl'] as String,
      port: (json['port'] as num?)?.toInt() ?? 443,
      guacPath: json['guacPath'] as String? ?? '/guacamole/',
      useHttps: json['useHttps'] as bool? ?? true,
      forwardTokenAsQuery: json['forwardTokenAsQuery'] as bool? ?? false,
    );
  }

  ConnectionProfile copyWith({
    String? name,
    String? serverUrl,
    int? port,
    String? guacPath,
    bool? useHttps,
    bool? forwardTokenAsQuery,
  }) {
    return ConnectionProfile(
      id: id,
      name: name ?? this.name,
      serverUrl: serverUrl ?? this.serverUrl,
      port: port ?? this.port,
      guacPath: guacPath ?? this.guacPath,
      useHttps: useHttps ?? this.useHttps,
      forwardTokenAsQuery: forwardTokenAsQuery ?? this.forwardTokenAsQuery,
    );
  }
}
