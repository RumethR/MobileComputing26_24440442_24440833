import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:photo_bridge/core/protocol.dart';
import 'package:photo_bridge/desktop/edge_server.dart';
import 'package:photo_bridge/desktop/tls_identity.dart';

void main() {
  late Directory root;
  late TlsIdentity identity;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('tls_test');
    identity = await TlsIdentity.loadOrCreate(Directory(p.join(root.path, 'tls')));
  });

  tearDown(() => root.delete(recursive: true));

  /// A client that trusts only [fingerprint], as the phone will (task T7).
  HttpClient trusting(String fingerprint) => HttpClient()
    ..badCertificateCallback =
        (cert, _, _) => '${sha256.convert(cert.der)}' == fingerprint;

  Future<EdgeServer> serve({required bool tls}) async {
    final server = EdgeServer(
      storageDir: p.join(root.path, 'storage'),
      resultsDir: p.join(root.path, 'results'),
      tls: tls ? identity.context : null,
    );
    await server.start(port: 0);
    addTearDown(server.stop);
    return server;
  }

  test('the certificate stays the same after a restart', () async {
    final again =
        await TlsIdentity.loadOrCreate(Directory(p.join(root.path, 'tls')));
    expect(again.fingerprint, identity.fingerprint);
  });

  for (final tls in [true, false]) {
    test('the same upload works with TLS ${tls ? 'on' : 'off'}', () async {
      final server = await serve(tls: tls);
      final client = trusting(identity.fingerprint);
      addTearDown(client.close);
      final base = Uri.parse('${tls ? 'https' : 'http'}://127.0.0.1:${server.port}');

      final health = await (await client.getUrl(
              base.replace(path: Protocol.healthPath))).close();
      expect(jsonDecode(await utf8.decodeStream(health)),
          containsPair('tls', tls));

      final bytes = List.generate(300000, (i) => i % 251);
      final req = await client.postUrl(base.replace(path: Protocol.photosPath));
      req.headers
        ..set(Protocol.hRequestId, 'r1')
        ..set(Protocol.hFilename, 'a.jpg')
        ..set(Protocol.hSha256, '${sha256.convert(bytes)}');
      req.add(bytes);
      final res = await req.close();
      await res.drain<void>();
      expect(res.statusCode, HttpStatus.created);

      await server.stop(); // waits for the log
      expect(await File(p.join(root.path, 'storage', 'a.jpg')).readAsBytes(),
          bytes);
      final log = await File(p.join(root.path, 'results', 'server_log.csv'))
          .readAsLines();
      expect(log[1], endsWith(',true,$tls,300000'));
    });
  }

  test('a client that expects another certificate refuses to connect',
      () async {
    final server = await serve(tls: true);
    final client = trusting('0' * 64);
    addTearDown(client.close);
    await expectLater(
        client.getUrl(Uri.parse(
            'https://127.0.0.1:${server.port}${Protocol.healthPath}')),
        throwsA(isA<HandshakeException>()));
  });

  test('TLS 1.2 is still accepted, for iOS 15', () async {
    final server = await serve(tls: true);
    final result = await Process.run('curl', [
      '-sk', '--tls-max', '1.2', '-o', p.join(root.path, 'out'),
      '-w', '%{http_code}',
      'https://127.0.0.1:${server.port}${Protocol.healthPath}',
    ]);
    expect(result.stdout, '200');
  }, skip: !Platform.isWindows && !Platform.isMacOS);
}
