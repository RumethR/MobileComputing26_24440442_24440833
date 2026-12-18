import 'dart:convert';
import 'dart:io';

import 'package:photo_bridge/core/protocol.dart';

/// Speaks the chunked upload part of docs/api.md and keeps everything in
/// memory, so the phone side can be built before the real edge node supports
/// it. It can also misbehave on purpose.
class FakeEdgeServer {
  final List<int> received = [];
  final List<int> chunkLengths = [];
  final Set<String?> requestIds = {};
  bool duplicate = false;
  bool hashMatches = true;

  /// Answer this many chunks with 409 and throw their bytes away.
  int rejectChunks = 0;

  /// Accept chunks but never move forward.
  bool stuck = false;

  /// Cut the connection when this many chunks have been answered.
  int? cutAfterChunks;

  late final HttpServer _server;
  Uri get baseUri => Uri.parse('http://127.0.0.1:${_server.port}');

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> stop() => _server.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    requestIds.add(req.headers.value(Protocol.hRequestId));
    final body = await req.fold(<int>[], (all, part) => all..addAll(part));
    final path = req.uri.path;

    if (path == Protocol.uploadsPath) {
      return duplicate
          ? _reply(req, 200, {'duplicate': true})
          : _reply(req, 201, {'uploadId': 'u1', 'nextOffset': received.length});
    }
    if (path == Protocol.completePath('u1')) {
      return hashMatches
          ? _reply(req, 201, {'verified': true})
          : _reply(req, 422, {'code': 'HASH_MISMATCH', 'verified': false});
    }
    if (path == Protocol.chunksPath('u1')) {
      if (chunkLengths.length == cutAfterChunks) {
        (await req.response.detachSocket(writeHeaders: false)).destroy();
        return;
      }
      chunkLengths.add(body.length);
      final offset = int.parse(req.uri.queryParameters['offset']!);
      if (rejectChunks > 0 || offset != received.length) {
        if (rejectChunks > 0) rejectChunks--;
        return _reply(req, 409,
            {'code': 'OFFSET_MISMATCH', 'nextOffset': received.length});
      }
      if (!stuck) received.addAll(body);
      return _reply(req, 200, {'nextOffset': received.length});
    }
    return _reply(req, 404, {'code': 'NOT_FOUND', 'error': 'Unknown path'});
  }

  Future<void> _reply(HttpRequest req, int status, Object body) {
    req.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
    return req.response.close();
  }
}
