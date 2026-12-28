import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:convert/convert.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../core/protocol.dart';
import '../core/upload_models.dart';
import 'hash_index.dart';
import 'photo_store.dart';
import 'upload_session_store.dart';

class EdgeServer {
  EdgeServer({
    required this.storageDir,
    required this.resultsDir,
    this.pairingToken, // null = pairing not required
    this.onStored,
  });

  final String storageDir;
  final String resultsDir;
  final String? pairingToken;

  /// Called once for every new photo, whole or chunked, after it is in the
  /// storage folder. The cloud queue starts here. The phone does not wait for it.
  final void Function(File stored)? onStored;

  late final PhotoStore _photos = PhotoStore(Directory(storageDir));
  late final HashIndex _index = HashIndex(Directory(storageDir));
  Future<void> _storeQueue = Future.value(); // one photo at a time

  HttpServer? _server;
  Future<void> _logQueue = Future.value(); // serialises CSV writes

  late final UploadSessionStore uploads =
      UploadSessionStore(Directory(p.join(storageDir, 'incomplete')));

  /// The chunk now arriving for each upload ID.
  final Map<String, _IncomingChunk> _incoming = {};

  /// One queue per chunked upload. Its steps run one after another, so two
  /// connections can never append to the same .part file at once.
  final Map<String, Future<void>> _uploadQueues = {};

  int _partCounter = 0;

  /// A chunk is held in memory until it is complete, so its size is limited.
  static const _maxChunk = 16 << 20;

  /// When Wi-Fi is cut, the computer may never be told. After this long without
  /// a byte the connection counts as lost.
  static const _silenceLimit = Duration(seconds: 60);

  static final _idPattern = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

  bool get running => _server != null;

  /// The port in use. Tests start on port 0, which lets the OS pick a free one.
  int? get port => _server?.port;

  Future<void> start({int port = Protocol.defaultPort}) async {
    await uploads.load();
    await Directory(storageDir).create(recursive: true);
    await Directory(resultsDir).create(recursive: true);
    await _setAsideOldLog();
    await _index.load();
    _server = await HttpServer.bind(InternetAddress.anyIPv4, port);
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
            {'status': 'ok', 'version': Protocol.version, 'tls': false});
        return;
      }

      if (pairingToken != null &&
          req.headers.value(Protocol.hPairingToken) != pairingToken) {
        await _error(req.response, HttpStatus.unauthorized, 'UNAUTHORIZED',
            'Pairing token missing or wrong');
        return;
      }

      if (req.method == 'GET' && path == Protocol.manifestPath) {
        final hashes = await _index.hashes();
        await _json(req.response, HttpStatus.ok,
            {'count': hashes.length, 'hashes': [...hashes]});
      } else if (req.method == 'POST' && path == Protocol.photosPath) {
        await _handleUpload(req);
      } else if (req.uri.pathSegments
          case ['v1', 'uploads', final id, 'status'] when req.method == 'GET') {
        await _handleStatus(req, id);
      } else if (req.method == 'POST' && path == Protocol.uploadsPath) {
        await _handleStart(req);
      } else if (req.uri.pathSegments
          case ['v1', 'uploads', final id, 'chunks'] when req.method == 'PUT') {
        await _handleChunk(req, id);
      } else if (req.uri.pathSegments
          case ['v1', 'uploads', final id, 'complete']
          when req.method == 'POST') {
        await _handleComplete(req, id);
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

    final name = _safeName(_decodeHeader(rawName));
    if (name == null) {
      await _error(req.response, HttpStatus.badRequest, 'BAD_REQUEST',
          'Invalid X-Filename');
      return;
    }

    // A retry after a cut has the same request ID, and the lost connection may
    // still hold the first .part file open. So every attempt gets its own file.
    final tmp = File(p.join(storageDir, '$id-${_partCounter++}.part'));
    final sink = tmp.openWrite();
    final digestOut = AccumulatorSink<Digest>();
    final digestIn = sha256.startChunkedConversion(digestOut);
    var bytes = 0;

    try {
      await for (final chunk in req.timeout(_silenceLimit)) {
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

    var duplicate = false;
    if (ok) {
      duplicate = !await _storeOnce(tmp, name, actual);
    } else {
      await tmp.delete();
    }

    _log(id, name, bytes, started, ended, ok);

    if (ok) {
      await _json(
          req.response, duplicate ? HttpStatus.ok : HttpStatus.created, {
        'bytes': bytes,
        'sha256': actual,
        'verified': true,
        'duplicate': duplicate,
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

  // --- Chunked upload ------------------------------------------------------

  /// `POST /v1/uploads`: start an upload, or get an unfinished one back.
  Future<void> _handleStart(HttpRequest req) async {
    final StartUploadRequest body;
    try {
      final json = jsonDecode(await utf8.decodeStream(req));
      final r = StartUploadRequest.fromJson(json as Map<String, dynamic>);
      final name = _safeName(r.filename);
      if (name == null || r.chunkSize > _maxChunk) {
        throw const FormatException('Invalid filename or chunkSize');
      }
      body = StartUploadRequest(
          filename: name,
          fileSize: r.fileSize,
          sha256: r.sha256,
          chunkSize: r.chunkSize);
    } on Object catch (e) {
      await _error(req.response, HttpStatus.badRequest, 'BAD_REQUEST', '$e');
      return;
    }

    if (await _index.has(body.sha256)) {
      await _json(req.response, HttpStatus.ok, {'duplicate': true});
      return;
    }

    final s = await uploads.openOrCreate(body);
    await _dropLostChunk(s);
    await _json(req.response, HttpStatus.created,
        {'uploadId': s.id, 'nextOffset': s.committedOffset});
  }

  /// `PUT /v1/uploads/{id}/chunks?offset=N`: store one chunk.
  Future<void> _handleChunk(HttpRequest req, String id) async {
    final s = await _findUpload(req, id);
    if (s == null) return;
    final offset = int.tryParse(req.uri.queryParameters['offset'] ?? '');
    if (offset == null || req.contentLength > _maxChunk) {
      await _error(req.response, HttpStatus.badRequest, 'BAD_REQUEST',
          'offset is required and a chunk may be at most $_maxChunk bytes');
      return;
    }

    // Receive the whole chunk before touching the file, so the .part file is
    // never open while another request wants to continue it.
    final incoming = _incoming[s.id] = _IncomingChunk(offset);
    try {
      await for (final data in req.timeout(_silenceLimit)) {
        if (incoming.dropped) break; // the phone already gave up on this one
        incoming.data.add(data);
        if (incoming.data.length > _maxChunk) {
          throw const FormatException('Chunk too large');
        }
      }
    } on Object {
      if (!incoming.dropped) await _dropLostChunk(s);
      rethrow;
    }

    final stored = await _inOrder(s, () async {
      if (incoming.dropped) return false;
      _incoming.remove(s.id);
      final length = incoming.data.length;
      if (!await _append(s, incoming)) {
        s.bytesReceived += length; // it crossed the network all the same
        return false;
      }
      await uploads.chunkStored(s, length);
      return true;
    });

    await _json(
        req.response,
        stored ? HttpStatus.ok : HttpStatus.conflict,
        stored
            ? {'nextOffset': s.committedOffset}
            : _offsetMismatch(s));
  }

  /// `GET /v1/uploads/{id}/status`: where an upload stands. The phone asks this
  /// after a lost connection.
  Future<void> _handleStatus(HttpRequest req, String id) async {
    final s = await _findUpload(req, id);
    if (s == null) return;
    await _dropLostChunk(s);
    await _json(req.response, HttpStatus.ok, {
      'uploadId': s.id,
      'size': s.size,
      'nextOffset': s.committedOffset,
      'state': s.state.wire,
    });
  }

  /// `POST /v1/uploads/{id}/complete`: check the hash and store the file.
  Future<void> _handleComplete(HttpRequest req, String id) async {
    final s = await _findUpload(req, id);
    if (s == null) return;
    final requestId = req.headers.value(Protocol.hRequestId);
    if (requestId == null || !_idPattern.hasMatch(requestId)) {
      await _error(req.response, HttpStatus.badRequest, 'BAD_REQUEST',
          'X-Request-Id is missing or invalid');
      return;
    }

    await _inOrder(s, () async {
      // If the answer to an earlier complete was lost, the state is no longer
      // inProgress and the same answer is given again.
      if (s.state != UploadState.inProgress || s.committedOffset != s.size) {
        return;
      }
      final part = uploads.partFile(s);
      final actual = await sha256.bind(part.openRead()).first;
      final ok = '$actual' == s.sha256;
      if (ok) {
        await _storeOnce(part, s.filename, s.sha256);
      } else {
        await part.delete();
      }
      await uploads.finish(s, ok ? UploadState.complete : UploadState.failed);
      _log(requestId, s.filename, s.size, s.startedUtc, DateTime.now().toUtc(),
          ok,
          uploadId: s.id,
          chunkSize: s.chunkSize,
          bytesReceived: s.bytesReceived);
    });
    if (s.state != UploadState.inProgress) _uploadQueues.remove(s.id);

    switch (s.state) {
      case UploadState.complete:
        await _json(req.response, HttpStatus.created,
            {'bytes': s.size, 'sha256': s.sha256, 'verified': true});
      case UploadState.failed:
        await _json(req.response, HttpStatus.unprocessableEntity, {
          'error': 'SHA-256 of received bytes does not match',
          'code': 'HASH_MISMATCH',
          'verified': false,
        });
      case UploadState.inProgress:
        await _json(req.response, HttpStatus.conflict, _offsetMismatch(s));
    }
  }

  Map<String, Object> _offsetMismatch(UploadSession s) => {
        'error': 'Expected the next byte at ${s.committedOffset}',
        'code': 'OFFSET_MISMATCH',
        'nextOffset': s.committedOffset,
      };

  /// Answers 404 and returns null if there is no such upload.
  Future<UploadSession?> _findUpload(HttpRequest req, String id) async {
    final s = uploads.byId(id);
    if (s == null) {
      await _error(
          req.response, HttpStatus.notFound, 'NOT_FOUND', 'Unknown upload ID');
    }
    return s;
  }

  /// Runs [step] after every earlier step of the same upload has finished.
  Future<T> _inOrder<T>(UploadSession s, Future<T> Function() step) {
    final result = (_uploadQueues[s.id] ?? Future.value()).then((_) => step());
    _uploadQueues[s.id] = result.then((_) {}, onError: (_) {});
    return result;
  }

  /// Writes the bytes of [chunk] to the .part file, unless they do not belong
  /// at its end.
  Future<bool> _append(UploadSession s, _IncomingChunk chunk) async {
    final bytes = chunk.data.takeBytes();
    if (s.state != UploadState.inProgress ||
        chunk.offset != s.committedOffset ||
        chunk.offset + bytes.length > s.size) {
      return false;
    }
    await uploads
        .partFile(s)
        .writeAsBytes(bytes, mode: FileMode.append, flush: true);
    return true;
  }

  /// Stops waiting for a chunk that was cut halfway, and keeps the part that
  /// arrived. Called when the connection breaks, and when the phone is back
  /// before the computer noticed the break.
  Future<void> _dropLostChunk(UploadSession s) => _inOrder(s, () async {
        final lost = _incoming.remove(s.id);
        if (lost == null) return;
        lost.dropped = true;
        final length = lost.data.length;
        await _append(s, lost);
        await uploads.chunkInterrupted(s, length);
      });

  // --- Deduplication -------------------------------------------------------

  /// Stores the verified [part], or deletes it and returns false if the same
  /// photo is stored already.
  ///
  /// Photos take turns here. If two copies arrive on two connections, both are
  /// new when they start. Checking and adding in one turn lets only the first
  /// one in.
  Future<bool> _storeOnce(File part, String name, String hash) =>
      _inTurn(() async {
        if (await _index.has(hash)) {
          await part.delete();
          return false;
        }
        final stored = await _photos.store(part, name);
        await _index.add(hash, p.basename(stored.path));
        onStored?.call(stored);
        return true;
      });

  /// Deletes every received photo, the index and all unfinished uploads, so an
  /// experiment run starts empty. The logs stay. Returns the number of photos.
  /// Do not call it while a phone is sending.
  Future<int> clearStorage() => _inTurn(() async {
        await uploads.clear();
        _uploadQueues.clear();
        return _index.clear();
      });

  Future<T> _inTurn<T>(Future<T> Function() step) {
    final result = _storeQueue.then((_) => step());
    _storeQueue = result.then((_) {}, onError: (_) {});
    return result;
  }

  // --- File names ----------------------------------------------------------

  /// The phone percent-encodes X-Filename, because a header cannot hold every
  /// character. A name sent without encoding is used as it is.
  String _decodeHeader(String value) {
    try {
      return Uri.decodeComponent(value);
    } on Object {
      return value;
    }
  }

  /// Keeps only the base name and drops characters Windows does not allow.
  /// Returns null if nothing usable is left.
  String? _safeName(String raw) {
    final name = raw
        .split(RegExp(r'[\\/]'))
        .last
        .replaceAll(RegExp(r'[\x00-\x1f:*?"<>|]'), '_')
        .trim();
    return name.isEmpty || name == '.' || name == '..' ? null : name;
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
        '${end.toIso8601String()},$ok,false,${bytesReceived ?? bytes}\n',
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

/// A chunk whose bytes are still arriving.
class _IncomingChunk {
  _IncomingChunk(this.offset);

  final int offset;
  final data = BytesBuilder(copy: false);

  /// Set when the phone has moved on. Late bytes must then be ignored.
  bool dropped = false;
}
