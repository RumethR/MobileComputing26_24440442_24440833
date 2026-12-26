import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:photo_bridge/core/protocol.dart';
import 'package:photo_bridge/desktop/edge_server.dart';
import 'package:photo_bridge/desktop/pairing_code.dart';

void main() {
  late Directory root;
  late EdgeServer server;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('edge_server_test');
    server = EdgeServer(
      storageDir: p.join(root.path, 'storage'),
      resultsDir: p.join(root.path, 'results'),
      pairingToken: '012345',
    );
    await server.start(port: 0);
  });

  tearDown(() async {
    await server.stop();
    await root.delete(recursive: true);
  });

  Future<int> upload({String? code}) async {
    final client = HttpClient();
    final bytes = [1, 2, 3];
    final req = await client.post(
        '127.0.0.1', server.port!, Protocol.photosPath);
    req.headers.set(Protocol.hRequestId, 'r1');
    req.headers.set(Protocol.hFilename, 'a.jpg');
    req.headers.set(Protocol.hSha256, '${sha256.convert(bytes)}');
    if (code != null) req.headers.set(Protocol.hPairingToken, code);
    req.add(bytes);
    final res = await req.close();
    await res.drain<void>();
    client.close();
    return res.statusCode;
  }

  File log() => File(p.join(root.path, 'results', 'server_log.csv'));

  /// Stopping the server waits until every log row is on disk.
  Future<List<String>> logLines() async {
    await server.stop();
    return log().readAsLines();
  }

  test('an upload needs the right pairing code', () async {
    expect(await upload(), HttpStatus.unauthorized);
    expect(await upload(code: '999999'), HttpStatus.unauthorized);
    expect(await upload(code: '012345'), HttpStatus.created);
    expect(await File(p.join(root.path, 'storage', 'a.jpg')).exists(), isTrue,
        reason: 'nobody listens to onStored here');
  });

  test('the log has the columns from docs/api.md', () async {
    await upload(code: '012345');
    final lines = await logLines();
    expect(
        lines.first,
        'request_id,upload_id,filename,bytes,chunk_size,'
        'started_utc,ended_utc,verified,tls,bytes_received');
    expect(lines[1].split(','), hasLength(10));
    expect(lines[1], startsWith('r1,,a.jpg,3,,'));
    expect(lines[1], endsWith(',true,false,3'));
  });

  test('every verified file is announced, a rejected one is not', () async {
    await server.stop();
    final stored = <String>[];
    server = EdgeServer(
      storageDir: p.join(root.path, 'storage'),
      resultsDir: p.join(root.path, 'results'),
      pairingToken: '012345',
      onStored: (f) => stored.add(p.basename(f.path)),
    );
    await server.start(port: 0);
    await upload(code: '999999');
    await upload(code: '012345');
    expect(stored, ['a.jpg']);
  });

  test('a log with the old columns is set aside, not mixed', () async {
    await server.stop();
    await log().writeAsString('request_id,upload_id,filename\nold,,x\n');
    await server.start(port: 0);
    await upload(code: '012345');
    expect((await logLines())[1], startsWith('r1,'));
    final files = await Directory(p.join(root.path, 'results')).list().length;
    expect(files, 2);
  });

  test('a pairing code is always six digits', () {
    for (var i = 0; i < 200; i++) {
      expect(newPairingCode(), matches(RegExp(r'^\d{6}$')));
    }
  });
}
