import 'dart:convert';
import 'dart:io';

import 'package:convert/convert.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../core/protocol.dart';

class EdgeServer {
  EdgeServer({required this.storageDir, required this.resultsDir});

  final String storageDir;
  final String resultsDir;
  HttpServer? _server;

  /// UI can listen to this to show received files.
  final void Function(String message)? onLog = null;

  bool get running => _server != null;

  Future<void> start({int port = Protocol.defaultPort}) async {
    await Directory(storageDir).create(recursive: true);
    await Directory(resultsDir).create(recursive: true);
    _server = await HttpServer.bind(InternetAddress.anyIPv4, port);
    _server!.listen(_handle);
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  Future<void> _handle(HttpRequest req) async {
    try {
      if (req.method == 'POST' && req.uri.path == Protocol.photosPath) {
        await _handleUpload(req);
      } else {
        await _json(req.response, HttpStatus.notFound, {'error': 'not found'});
      }
    } catch (e) {
      await _json(req.response, HttpStatus.internalServerError, {'error': '$e'});
    }
  }

  Future<void> _handleUpload(HttpRequest req) async {
    final id = req.headers.value(Protocol.hRequestId) ??
        DateTime.now().microsecondsSinceEpoch.toString();
    // basename strips any path the client might send
    final name = p.basename(req.headers.value(Protocol.hFilename) ?? '$id.bin');
    final expected = req.headers.value(Protocol.hSha256)?.toLowerCase();
    final started = DateTime.now().toUtc();

    final tmp = File(p.join(storageDir, '$id.part'));
    final sink = tmp.openWrite();
    final digestOut = AccumulatorSink<Digest>();
    final digestIn = sha256.startChunkedConversion(digestOut);
    var bytes = 0;

    await for (final chunk in req) {
      digestIn.add(chunk);
      sink.add(chunk);
      bytes += chunk.length;
    }
    digestIn.close();
    await sink.close();

    final actual = digestOut.events.single.toString();
    final ok = expected == null || expected == actual;
    final ended = DateTime.now().toUtc();

    if (ok) {
      final dest = File(p.join(storageDir, name));
      if (await dest.exists()) await dest.delete(); // Windows can't overwrite on rename
      await tmp.rename(dest.path);
    } else {
      await tmp.delete();
    }

    await File(p.join(resultsDir, 'server_log.csv')).writeAsString(
      '$id,$name,$bytes,${started.toIso8601String()},${ended.toIso8601String()},$ok\n',
      mode: FileMode.append,
    );

    await _json(
      req.response,
      ok ? HttpStatus.created : HttpStatus.unprocessableEntity,
      {'bytes': bytes, 'sha256': actual, 'verified': ok},
    );
  }

  Future<void> _json(HttpResponse res, int status, Object body) async {
    res.statusCode = status;
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(body));
    await res.close();
  }
}