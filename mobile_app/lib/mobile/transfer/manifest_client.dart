import 'dart:convert';
import 'dart:io';

import '../../core/protocol.dart';
import 'edge_tls.dart';
import 'transfer_types.dart';

/// Fetches the hashes of every file the edge node already has.
class ManifestClient {
  ManifestClient(this.connection, {HttpClient? client})
      : _client = client ?? pinnedHttpClient(connection.fingerprint);

  final EdgeConnection connection;
  final HttpClient _client;

  Future<Set<String>> fetch(String requestId) async {
    final req = await _client
        .getUrl(connection.baseUri.replace(path: Protocol.manifestPath));
    req.headers.set(Protocol.hRequestId, requestId);
    if (connection.pairingToken case final token?) {
      req.headers.set(Protocol.hPairingToken, token);
    }
    final res = await req.close();
    final text = await utf8.decodeStream(res);
    if (res.statusCode != HttpStatus.ok) {
      throw HttpException('Manifest request answered ${res.statusCode}');
    }
    final json = jsonDecode(text) as Map<String, dynamic>;
    return {
      for (final h in json['hashes'] as List) (h as String).toLowerCase(),
    };
  }

  void close() => _client.close();
}
