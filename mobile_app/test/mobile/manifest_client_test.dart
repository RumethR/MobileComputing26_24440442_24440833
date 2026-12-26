// Kept apart from the widget tests: testWidgets replaces HttpClient with a fake
// that answers 400 to everything, for the whole file.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:photo_bridge/core/protocol.dart';
import 'package:photo_bridge/mobile/transfer/manifest_client.dart';
import 'package:photo_bridge/mobile/transfer/transfer_types.dart';

void main() {
  test('the manifest is fetched with the pairing code', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    String? token;
    server.listen((req) {
      token = req.headers.value(Protocol.hPairingToken);
      req.response
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'count': 1, 'hashes': ['AB']}))
        ..close();
    });
    final client = ManifestClient(EdgeConnection(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        pairingToken: '012345'));
    addTearDown(client.close);
    expect(await client.fetch('r1'), {'ab'});
    expect(token, '012345');
  });
}
