import 'dart:convert';
import 'dart:io';

import 'package:kelivela_open/kelivela.dart';

Future<void> main() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final files = <String, List<int>>{};
  var ready = false;
  var closed = false;
  server.listen((request) async {
    final path = request.uri.path;
    final body = await utf8.decoder.bind(request).join();
    void send(int status, Map<String, dynamic>? payload) {
      request.response.statusCode = status;
      if (payload != null) {
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode(payload));
      }
      request.response.close();
    }

    if (path == '/sandbox/v1/info') {
      return send(200, {'protocolVersion': '0.1.0', 'capabilities': ['files.read']});
    }
    if (request.headers.value('Authorization') != 'Bearer token') {
      return send(401, {'error': {'code': 'UNAUTHENTICATED'}});
    }
    if (path == '/sandbox/v1/sandboxes') {
      ready = false;
      return send(202, {'id': 'sbx-1', 'state': 'creating'});
    }
    if (path == '/sandbox/v1/sandboxes/sbx-1') {
      if (!ready) {
        ready = true;
        return send(200, {'id': 'sbx-1', 'state': 'ready'});
      }
      return send(200, {'id': 'sbx-1', 'state': closed ? 'closed' : 'ready'});
    }
    if (path.endsWith('/files')) {
      final target = request.uri.queryParameters['path'] ?? '';
      if (request.method == 'PUT') {
        final payload = jsonDecode(body) as Map<String, dynamic>;
        files[target] = base64Decode(payload['contentBase64'] as String);
        return send(200, {'path': target, 'name': target, 'size': files[target]!.length});
      }
      if (request.method == 'DELETE') {
        files.remove(target);
        return send(204, null);
      }
      final data = files[target];
      if (data == null) return send(404, {'error': {'code': 'NOT_FOUND'}});
      return send(200, {'path': target, 'name': target, 'size': data.length,
        'contentBase64': base64Encode(data)});
    }
    if (path.endsWith('/entries')) {
      return send(200, {'entries': files.keys.map((name) => {'path': name, 'name': name}).toList()});
    }
    if (path.endsWith('/operations')) {
      return send(202, {'id': 'op-1', 'sandboxId': 'sbx-1', 'kind': 'command', 'state': 'queued'});
    }
    if (path.startsWith('/sandbox/v1/operations/')) {
      return send(200, {'id': 'op-1', 'sandboxId': 'sbx-1', 'kind': 'command',
        'state': 'succeeded', 'exitCode': 0});
    }
    send(404, {'error': {'code': 'NOT_FOUND'}});
  });

  final client = Client('http://127.0.0.1:${server.port}', 'token');
  try {
    final info = await client.info();
    _check(info.protocolVersion == '0.1.0', 'info');
    final sandbox = await client.waitSandbox(
      (await client.createSandbox('create', CreateSandboxRequest(
        templateId: 'reference',
        templateVersion: '1',
        capabilities: ['files.read', 'files.write', 'commands.execute'],
        requirements: const Controls(network: 'deny', isolation: 'none'),
      ))).id,
      const Duration(seconds: 2),
    );
    await client.writeFile(sandbox.id, 'note.txt', utf8.encode('hello'));
    final (data, _) = await client.readFile(sandbox.id, 'note.txt');
    _check(utf8.decode(data) == 'hello', 'file round trip');
    final operation = await client.waitOperation(
      (await client.submitOperation(sandbox.id, 'echo',
        SubmitOperationRequest(argv: ['echo', 'ok']))).id,
      const Duration(seconds: 2),
    );
    _check(operation.exitCode == 0, 'operation');
    await client.deleteFile(sandbox.id, 'note.txt');
    try {
      await client.readFile(sandbox.id, 'note.txt');
      throw StateError('expected missing file');
    } on APIException catch (error) {
      _check(error.code == 'NOT_FOUND', 'not found');
    }
    print('Dart SDK self-test passed');
  } finally {
    client.close();
    await server.close(force: true);
  }
}

void _check(bool condition, String label) {
  if (!condition) throw StateError('assertion failed: $label');
}
