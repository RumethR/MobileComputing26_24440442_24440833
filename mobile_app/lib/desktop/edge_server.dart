import 'dart:convert';
import 'dart:io';

import 'package:convert/convert.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'upload_session_store.dart';
import '../core/protocol.dart';
import 'photo_store.dart';

class EdgeServer {
  EdgeServer({
    required this.storageDir,
    required this.resultsDir,
    this.pairingToken, // null = pairing not required
    this.tls, // null = plain HTTP
    this.onStored,
  });

  final String storageDir;
  final String resultsDir;
  final String? pairingToken;
  final SecurityContext? tls;

  /// Called with every verified file, after it is in the storage folder. The
  /// cloud queue starts here. The phone does not wait for it.
  final void Function(File stored)? onStored;

  late final PhotoStore _photos = PhotoStore(Directory(storageDir));

  HttpServer? _server;
  Future<void> _logQueue = Future.value(); // serialises CSV writes

  late final UploadSessionStore uploads =
      UploadSessionStore(Directory(p.join(storageDir, 'incomplete')));

  static final _idPattern = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

  bool get running => _server != null;

  /// The port in use. Tests start on port 0, which lets the OS pick a free one.
  int? get port => _server?.port;

  Future<void> start({int port = Protocol.defaultPort}) async {
    await uploads.load();
    await Directory(storageDir).create(recursive: true);
    await Directory(resultsDir).create(recursive: true);
    await _setAsideOldLog();
    final context = tls;
    _server = context == null
        ? await HttpServer.bind(InternetAddress.anyIPv4, port)
        : await HttpServer.bindSecure(InternetAddress.anyIPv4, port, context);
    _server!.listen(_handle);
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
    await _logQueue; // rows still being written must not be lost
  }

  Future<void> _handle(HttpRequest req) async {
    try {
      final path = req.uri.path;

      if (req.method == 'GET' && path == Protocol.healthPath) {
        await _json(req.response, HttpStatus.ok,
            {'status': 'ok', 'version': Protocol.version, 'tls': tls != null});
        return;
      }

      if (pairingToken != null &&
          req.headers.value(Protocol.hPairingToken) != pairingToken) {
        await _error(req.response, HttpStatus.unauthorized, 'UNAUTHORIZED',
            'Pairing token missing or wrong');
        return;
      }

      if (req.method == 'POST' && path == Protocol.photosPath) {
        await _handleUpload(req);
      } else if (req.uri.pathSegments
          case ['v1', 'uploads', final id, 'status'] when req.method == 'GET') {
        await _handleStatus(req, id);
      } else {
        await _error(
            req.response, HttpStatus.notFound, 'NOT_FOUND', 'Unknown path');
      }
    } catch (e) {
      try {
        await _error(
            req.response, HttpStatus.internalServerError, 'SERVER_ERROR', '$e');
      } catch (_) {}
    }
  }

  Future<void> _handleUpload(HttpRequest req) async {
    final started = DateTime.now().toUtc();

    final id = req.headers.value(Protocol.hRequestId);
    final rawName = req.headers.value(Protocol.hFilename);
    final expected = req.headers.value(Protocol.hSha256)?.toLowerCase();

    if (id == null || rawName == null || expected == null) {
      await _error(req.response, HttpStatus.badRequest, 'BAD_REQUEST',
          'X-Request-Id, X-Filename and X-Sha256 headers are required');
      return;
    }
    if (!_idPattern.hasMatch(id)) {
      await _error(req.response, HttpStatus.badRequest, 'BAD_REQUEST',
          'X-Request-Id must be 1-64 characters: letters, digits, - or _');
      return;
    }

    // Keep only the base name and drop characters Windows does not allow.
    var name = rawName.split(RegExp(r'[\\/]')).last
        .replaceAll(RegExp(r'[:*?"<>|]'), '_')
        .trim();
    if (name.isEmpty || name == '.' || name == '..') {
      await _error(req.response, HttpStatus.badRequest, 'BAD_REQUEST',
          'Invalid X-Filename');
      return;
    }

    final tmp = File(p.join(storageDir, '$id.part'));
    final sink = tmp.openWrite();
    final digestOut = AccumulatorSink<Digest>();
    final digestIn = sha256.startChunkedConversion(digestOut);
    var bytes = 0;

    try {
      await for (final chunk in req) {
        digestIn.add(chunk);
        sink.add(chunk);
        bytes += chunk.length;
      }
    } catch (_) {
      // Connection dropped mid-upload: never keep a partial file as a photo.
      try {
        await sink.close();
      } catch (_) {}
      if (await tmp.exists()) await tmp.delete();
      _log(id, name, bytes, started, DateTime.now().toUtc(), false);
      return;
    }

    digestIn.close();
    await sink.close();

    final actual = digestOut.events.single.toString();
    final ok = expected == actual;
    final ended = DateTime.now().toUtc();

    if (ok) {
      // Stored first, on its own line: `onStored?.call(await ...)` would skip the
      // storing whenever nobody listens.
      final stored = await _photos.store(tmp, name);
      onStored?.call(stored);
    } else {
      await tmp.delete();
    }

    _log(id, name, bytes, started, ended, ok);

    if (ok) {
      await _json(req.response, HttpStatus.created, {
        'bytes': bytes,
        'sha256': actual,
        'verified': true,
        'duplicate': false,
      });
    } else {
      await _json(req.response, HttpStatus.unprocessableEntity, {
        'error': 'SHA-256 of received bytes does not match X-Sha256',
        'code': 'HASH_MISMATCH',
        'bytes': bytes,
        'sha256': actual,
        'verified': false,
      });
    }
  }

  /// `GET /v1/uploads/{id}/status`: where an upload stands.
  Future<void> _handleStatus(HttpRequest req, String id) async {
    final s = uploads.byId(id);
    if (s == null) {
      await _error(
          req.response, HttpStatus.notFound, 'NOT_FOUND', 'Unknown upload ID');
      return;
    }
    await _json(req.response, HttpStatus.ok, {
      'uploadId': s.id,
      'size': s.size,
      'nextOffset': s.committedOffset,
      'state': s.state.wire,
    });
  }

  // --- CSV metrics log -----------------------------------------------------

  static const _logHeader = 'request_id,upload_id,filename,bytes,chunk_size,'
      'started_utc,ended_utc,verified,tls,bytes_received';

  /// [uploadId] and [chunkSize] stay empty for whole-file uploads.
  ///
  /// [bytesReceived] is every byte that arrived, counting repeats. Chunked
  /// uploads pass [UploadSession.bytesReceived]. A whole-file request cannot
  /// repeat bytes, so there it equals [bytes].
  void _log(String id, String name, int bytes, DateTime start, DateTime end,
      bool ok, {String uploadId = '', int? chunkSize, int? bytesReceived}) {
    _logQueue = _logQueue.then((_) async {
      final f = File(p.join(resultsDir, 'server_log.csv'));
      if (!await f.exists()) {
        await f.writeAsString('$_logHeader\n');
      }
      await f.writeAsString(
        '$id,$uploadId,${_csv(name)},$bytes,${chunkSize ?? ''},'
        '${start.toIso8601String()},'
        '${end.toIso8601String()},$ok,${tls != null},${bytesReceived ?? bytes}\n',
        mode: FileMode.append,
      );
    }).catchError((_) {});
  }

  /// Rows with different columns must not share a file, so a log written by an
  /// older version is renamed and a new one is started.
  Future<void> _setAsideOldLog() async {
    final f = File(p.join(resultsDir, 'server_log.csv'));
    if (!await f.exists()) return;
    final lines = await f.readAsLines();
    if (lines.isEmpty || lines.first == _logHeader) return;
    final stamp = DateTime.now().millisecondsSinceEpoch;
    await f.rename(p.join(resultsDir, 'server_log_old_$stamp.csv'));
  }

  String _csv(String s) => (s.contains(',') || s.contains('"'))
      ? '"${s.replaceAll('"', '""')}"'
      : s;

  // --- Responses -----------------------------------------------------------

  Future<void> _error(
      HttpResponse res, int status, String code, String message) =>
      _json(res, status, {'error': message, 'code': code});

  Future<void> _json(HttpResponse res, int status, Object body) async {
    res.statusCode = status;
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(body));
    await res.close();
  }
}