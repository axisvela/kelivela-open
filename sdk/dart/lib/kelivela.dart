library kelivela_open;

import 'dart:convert';
import 'dart:io';

const protocolVersion = '0.1.0';

class APIException implements Exception {
  APIException(this.status, this.code, this.message,
      {this.requestId = '', this.operationId = ''});

  final int status;
  final String code;
  final String message;
  final String requestId;
  final String operationId;

  @override
  String toString() => 'kelivela: $code: $message';
}

class Controls {
  const Controls({required this.network, required this.isolation});
  final String network;
  final String isolation;
  Map<String, dynamic> toJson() => {'network': network, 'isolation': isolation};
}

class Limits {
  const Limits({this.maxFileBytes = 0, this.maxOutputBytes = 0, this.commandTimeoutMs = 0});
  final int maxFileBytes;
  final int maxOutputBytes;
  final int commandTimeoutMs;
}

class Sandbox {
  const Sandbox({required this.id, required this.state, this.revision = 0,
    this.templateId = '', this.templateVersion = '', this.createdAt = '',
    this.expiresAt, this.closedAt, this.capabilities = const [],
    this.limits = const Limits(), this.controls});
  final String id;
  final String state;
  final int revision;
  final String templateId;
  final String templateVersion;
  final String createdAt;
  final String? expiresAt;
  final String? closedAt;
  final List<String> capabilities;
  final Limits limits;
  final Controls? controls;
}

class FileEntry {
  const FileEntry({required this.path, required this.name, this.isDir = false,
    this.size = 0, this.version});
  final String path;
  final String name;
  final bool isDir;
  final int size;
  final String? version;
}

class Operation {
  const Operation({required this.id, required this.sandboxId, required this.kind,
    required this.state, this.revision = 0, this.stopEvidence, this.exitCode,
    this.stdout = '', this.stderr = '', this.truncated = false, this.errorCode,
    this.createdAt = '', this.updatedAt = ''});
  final String id;
  final String sandboxId;
  final String kind;
  final String state;
  final int revision;
  final String? stopEvidence;
  final int? exitCode;
  final String stdout;
  final String stderr;
  final bool truncated;
  final String? errorCode;
  final String createdAt;
  final String updatedAt;
  bool get terminal => const {'succeeded', 'failed', 'canceled', 'outcome_unknown'}.contains(state);
}

class Info {
  const Info(this.protocolVersion, this.capabilities);
  final String protocolVersion;
  final List<String> capabilities;
}

class CreateSandboxRequest {
  CreateSandboxRequest({required this.templateId, required this.templateVersion,
    this.ttlSeconds = 60, this.capabilities = const [], required this.requirements});
  final String templateId;
  final String templateVersion;
  final int ttlSeconds;
  final List<String> capabilities;
  final Controls requirements;
  Map<String, dynamic> toJson() => {
    'templateId': templateId, 'templateVersion': templateVersion,
    'ttlSeconds': ttlSeconds, 'capabilities': capabilities,
    'requirements': requirements.toJson(),
  };
}

class SubmitOperationRequest {
  SubmitOperationRequest({this.kind = 'command', required this.argv, this.dir,
    this.timeoutMs, this.maxOutputBytes});
  final String kind;
  final List<String> argv;
  final String? dir;
  final int? timeoutMs;
  final int? maxOutputBytes;
  Map<String, dynamic> toJson() => {
    'kind': kind, 'argv': argv,
    if (dir != null && dir!.isNotEmpty) 'dir': dir,
    if (timeoutMs != null) 'timeoutMs': timeoutMs,
    if (maxOutputBytes != null) 'maxOutputBytes': maxOutputBytes,
  };
}

class Client {
  Client(this.baseUrl, this.token, {this.timeout = const Duration(seconds: 10)})
      : _http = HttpClient()..connectionTimeout = timeout {
    if (baseUrl.isEmpty) throw ArgumentError('baseUrl is required');
    if (token.isEmpty) throw ArgumentError('token is required');
  }

  final String baseUrl;
  final String token;
  final Duration timeout;
  final HttpClient _http;

  String get _base => '${baseUrl.replaceAll(RegExp(r'/+$'), '')}/sandbox/v1';

  Future<Info> info() async {
    final value = await _request('GET', '/info');
    return Info(value['protocolVersion'] as String? ?? '',
        _strings(value['capabilities']));
  }

  Future<Sandbox> createSandbox(String key, CreateSandboxRequest request) async {
    _requireKey(key);
    return _sandbox(await _request('POST', '/sandboxes', body: request.toJson(), key: key));
  }

  Future<Sandbox> getSandbox(String id) async =>
      _sandbox(await _request('GET', '/sandboxes/${_quote(id)}'));

  Future<Sandbox> attachSandbox(String id) async =>
      _sandbox(await _request('POST', '/sandboxes/${_quote(id)}/attach'));

  Future<Sandbox> closeSandbox(String id, String key) async {
    _requireKey(key);
    return _sandbox(await _request('POST', '/sandboxes/${_quote(id)}/close', key: key));
  }

  Future<Sandbox> waitSandbox(String id, Duration limit) =>
      _waitSandbox(id, limit, false);
  Future<Sandbox> waitSandboxClosed(String id, Duration limit) =>
      _waitSandbox(id, limit, true);

  Future<Sandbox> _waitSandbox(String id, Duration limit, bool closed) async {
    final deadline = DateTime.now().add(limit);
    while (true) {
      final value = await getSandbox(id);
      final done = closed
          ? const {'closed', 'failed', 'cleanup_unknown'}.contains(value.state)
          : const {'ready', 'closed', 'failed', 'cleanup_unknown'}.contains(value.state);
      if (done) return value;
      if (DateTime.now().isAfter(deadline)) {
        throw APIException(504, 'DEADLINE_EXCEEDED', 'sandbox $id remained ${value.state}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  Future<FileEntry> writeFile(String id, String path, List<int> data,
      {String? expectedVersion}) async {
    final body = <String, dynamic>{'contentBase64': base64Encode(data)};
    if (expectedVersion != null && expectedVersion.isNotEmpty) {
      body['expectedVersion'] = expectedVersion;
    }
    return _entry(await _request('PUT',
        '/sandboxes/${_quote(id)}/files?path=${_quote(path)}', body: body));
  }

  Future<(List<int>, FileEntry)> readFile(String id, String path) async {
    final value = await _request('GET',
        '/sandboxes/${_quote(id)}/files?path=${_quote(path)}');
    return (base64Decode(value['contentBase64'] as String? ?? ''), _entry(value));
  }

  Future<List<FileEntry>> listEntries(String id, [String path = '']) async {
    final value = await _request('GET',
        '/sandboxes/${_quote(id)}/entries?path=${_quote(path)}');
    return (value['entries'] as List? ?? const [])
        .map((item) => _entry(item as Map<String, dynamic>)).toList();
  }

  Future<void> deleteFile(String id, String path, {bool recursive = false}) async {
    final suffix = recursive ? '&recursive=true' : '';
    await _request('DELETE', '/sandboxes/${_quote(id)}/files?path=${_quote(path)}$suffix');
  }

  Future<Operation> submitOperation(String id, String key,
      SubmitOperationRequest request) async {
    _requireKey(key);
    return _operation(await _request('POST',
        '/sandboxes/${_quote(id)}/operations', body: request.toJson(), key: key));
  }

  Future<Operation> getOperation(String id) async =>
      _operation(await _request('GET', '/operations/${_quote(id)}'));

  Future<Operation> cancelOperation(String id, String key) async {
    _requireKey(key);
    return _operation(await _request('POST',
        '/operations/${_quote(id)}/cancel', key: key));
  }

  Future<Operation> waitOperation(String id, Duration limit) async {
    final deadline = DateTime.now().add(limit);
    while (true) {
      final value = await getOperation(id);
      if (value.terminal) return value;
      if (DateTime.now().isAfter(deadline)) {
        throw APIException(504, 'DEADLINE_EXCEEDED', 'operation $id remained ${value.state}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  Future<Map<String, dynamic>> _request(String method, String path,
      {Map<String, String>? query, Object? body, String? key}) async {
    var uri = Uri.parse(_base + path);
    if (query != null) uri = uri.replace(queryParameters: {...uri.queryParameters, ...query});
    final request = await _http.openUrl(method, uri);
    request.headers.set('Authorization', 'Bearer $token');
    if (key != null && key.isNotEmpty) request.headers.set('Idempotency-Key', key);
    if (body != null) {
      final data = utf8.encode(jsonEncode(body));
      request.headers.contentType = ContentType.json;
      request.add(data);
    }
    final response = await request.close().timeout(timeout);
    final text = await utf8.decoder.bind(response).join();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _error(response.statusCode, text);
    }
    if (text.trim().isEmpty) return <String, dynamic>{};
    final value = jsonDecode(text);
    if (value is! Map<String, dynamic>) {
      throw APIException(502, 'UNAVAILABLE', 'response is not a JSON object');
    }
    return value;
  }

  APIException _error(int status, String text) {
    try {
      final value = jsonDecode(text) as Map<String, dynamic>;
      final detail = value['error'] as Map<String, dynamic>?;
      if (detail != null && detail['code'] != null) {
        return APIException(status, detail['code'] as String,
            detail['message'] as String? ?? '',
            requestId: detail['requestId'] as String? ?? '',
            operationId: detail['operationId'] as String? ?? '');
      }
    } catch (_) {}
    return APIException(status, 'UNAVAILABLE', 'unexpected status $status');
  }

  Sandbox _sandbox(Map<String, dynamic> value) {
    final limits = value['limits'] as Map<String, dynamic>?;
    final controls = value['controls'] as Map<String, dynamic>?;
    return Sandbox(id: value['id'] as String? ?? '', state: value['state'] as String? ?? '',
        revision: value['revision'] as int? ?? 0,
        templateId: value['templateId'] as String? ?? '',
        templateVersion: value['templateVersion'] as String? ?? '',
        createdAt: value['createdAt'] as String? ?? '',
        expiresAt: value['expiresAt'] as String?,
        closedAt: value['closedAt'] as String?,
        capabilities: _strings(value['capabilities']),
        limits: Limits(
            maxFileBytes: limits?['maxFileBytes'] as int? ?? 0,
            maxOutputBytes: limits?['maxOutputBytes'] as int? ?? 0,
            commandTimeoutMs: limits?['commandTimeoutMs'] as int? ?? 0),
        controls: controls == null ? null : Controls(
            network: controls['network'] as String? ?? '',
            isolation: controls['isolation'] as String? ?? ''));
  }

  Operation _operation(Map<String, dynamic> value) {
    final error = value['error'] as Map<String, dynamic>?;
    return Operation(id: value['id'] as String? ?? '', sandboxId: value['sandboxId'] as String? ?? '',
        kind: value['kind'] as String? ?? '', state: value['state'] as String? ?? '',
        revision: value['revision'] as int? ?? 0,
        stopEvidence: value['stopEvidence'] as String?,
        exitCode: value['exitCode'] as int?,
        stdout: value['stdout'] as String? ?? '', stderr: value['stderr'] as String? ?? '',
        truncated: value['truncated'] as bool? ?? false,
        errorCode: error?['code'] as String?,
        createdAt: value['createdAt'] as String? ?? '',
        updatedAt: value['updatedAt'] as String? ?? '');
  }

  FileEntry _entry(Map<String, dynamic> value) => FileEntry(
      path: value['path'] as String? ?? '', name: value['name'] as String? ?? '',
      isDir: value['isDir'] as bool? ?? false, size: value['size'] as int? ?? 0,
      version: value['version'] as String?);

  static List<String> _strings(Object? value) =>
      value is List ? value.map((item) => '$item').toList() : <String>[];

  static void _requireKey(String key) {
    if (key.isEmpty) throw ArgumentError('idempotencyKey is required');
  }

  static String _quote(String value) => Uri.encodeQueryComponent(value);

  void close() => _http.close(force: true);
}
