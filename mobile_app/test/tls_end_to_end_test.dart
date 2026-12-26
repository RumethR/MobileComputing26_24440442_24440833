// The real phone code against the real edge node, with TLS on.

import 'dart:io';

import 'package:basic_utils/basic_utils.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:photo_bridge/desktop/edge_server.dart';
import 'package:photo_bridge/desktop/tls_identity.dart';
import 'package:photo_bridge/mobile/transfer/chunked_uploader.dart';
import 'package:photo_bridge/mobile/transfer/edge_tls.dart';
import 'package:photo_bridge/mobile/transfer/manifest_client.dart';
import 'package:photo_bridge/mobile/transfer/prepare.dart';
import 'package:photo_bridge/mobile/transfer/transfer_types.dart';
import 'package:photo_bridge/mobile/transfer/upload_api.dart';
import 'package:photo_bridge/mobile/transfer/whole_uploader.dart';

void main() {
  late Directory root;
  late TlsIdentity identity;
  late EdgeServer server;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('tls_end_to_end');
    identity =
        await TlsIdentity.loadOrCreate(Directory(p.join(root.path, 'tls')));
    server = EdgeServer(
      storageDir: p.join(root.path, 'storage'),
      resultsDir: p.join(root.path, 'results'),
      pairingToken: '012345',
      tls: identity.context,
    );
    await server.start(port: 0);
  });

  tearDown(() async {
    await server.stop();
    await root.delete(recursive: true);
  });

  EdgeConnection connection(String? fingerprint, {int? port}) => EdgeConnection(
        baseUri: Uri.parse('https://127.0.0.1:${port ?? server.port}'),
        pairingToken: '012345',
        fingerprint: fingerprint,
      );

  UploadApi newApi(String? fingerprint, {int? port}) {
    final api = UploadApi(connection(fingerprint, port: port));
    addTearDown(api.close);
    return api;
  }

  test('the phone reads the fingerprint that the desktop shows', () async {
    expect(await readFingerprint('127.0.0.1', server.port!),
        identity.fingerprint);
  });

  for (final chunked in [true, false]) {
    test('a ${chunked ? 'chunked' : 'whole'} upload arrives and is logged',
        () async {
      final api = newApi(identity.fingerprint);
      await api.checkConnection('check');
      final bytes = List.generate(700000, (i) => i % 251);
      final file = await File(p.join(root.path, 'a')).writeAsBytes(bytes);
      final item = await prepareItem(file, 'a.jpg');
      final FileUploader uploader = chunked
          ? ChunkedUploader(api, chunkSize: 256 << 10)
          : WholeUploader(api);
      expect((await uploader.upload(item)).result, TransferResult.ok);

      final manifest = ManifestClient(connection(identity.fingerprint));
      addTearDown(manifest.close);
      expect(await manifest.fetch('m'), {item.sha256});

      await server.stop(); // waits for the log
      expect(await File(p.join(root.path, 'storage', 'a.jpg')).readAsBytes(),
          bytes);
      final log = await File(p.join(root.path, 'results', 'server_log.csv'))
          .readAsLines();
      expect(log[1], endsWith(',true,true,700000'));
    });
  }

  test('an unknown certificate is refused', () async {
    for (final fingerprint in ['0' * 64, null]) {
      await expectLater(newApi(fingerprint).checkConnection('r'),
          throwsA(isA<HandshakeException>()));
      final manifest = ManifestClient(connection(fingerprint));
      addTearDown(manifest.close);
      await expectLater(
          manifest.fetch('r'), throwsA(isA<HandshakeException>()));
    }
  });

  // The certificate is public, so an impostor can send it along. It must not
  // help without the private key that belongs to it.
  test('an impostor that sends the trusted certificate along is refused',
      () async {
    final pair = CryptoUtils.generateEcKeyPair();
    final key = pair.privateKey as ECPrivateKey;
    const issuer = {'CN': 'Photo Bridge edge node'}; // claims to be signed by it
    final own = X509Utils.generateSelfSignedCertificate(
        key,
        X509Utils.generateEccCsrPem(
            {'CN': 'Impostor'}, key, pair.publicKey as ECPublicKey),
        30,
        issuer: issuer);
    final trusted =
        await File(p.join(root.path, 'tls', 'edge_cert.pem')).readAsString();

    final context = SecurityContext()
      ..useCertificateChainBytes('$own\n$trusted\n'.codeUnits)
      ..usePrivateKeyBytes(CryptoUtils.encodeEcPrivateKeyToPem(key).codeUnits);
    final impostor =
        await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, context);
    addTearDown(() => impostor.close(force: true));
    var requests = 0;
    impostor.listen((req) {
      requests++;
      req.response.close();
    }, onError: (_) {});

    await expectLater(
        newApi(identity.fingerprint, port: impostor.port).checkConnection('r'),
        throwsA(isA<HandshakeException>()));
    expect(requests, 0);
  });
}
