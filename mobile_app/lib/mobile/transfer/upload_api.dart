import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../core/protocol.dart';
import '../../core/upload_models.dart';
import 'edge_tls.dart';
import 'transfer_types.dart';

/// A message the user can act on.
String describeError(Object e) => switch (e) {
      EdgeApiException(status: HttpStatus.unauthorized) =>
        'Wrong pairing code. Check the code shown on the computer.',
      EdgeApiException() => e.message,
      TlsException() => 'No secure connection. Check that TLS is also on in '
          'Photo Bridge on the computer.',
      IOException() => 'Could not reach the computer. Check the address, that '
          'the server is started with the same TLS setting and that both are '
          'on the same Wi-Fi.',
      _ => '$e',
    };

/// The edge node answered, but with an error the caller cannot recover from.
class EdgeApiException implements Exception {
  EdgeApiException(this.status, this.code, this.message);

  final int status;
  final String? code;
  final String message;

  @override
  String toString() => 'Edge node answered $status ${code ?? ''}: $message';
}

/// Answer to `POST /v1/uploads`.
class StartReply {
  const StartReply.started(String this.uploadId, this.nextOffset)
    : duplicate = false;
  const StartReply.duplicate()
    : uploadId = null,
      nextOffset = 0,
      duplicate = true;

  final String? uploadId;

  /// Above zero when the edge node already holds part of this file.
  final int nextOffset;
  final bool duplicate;
}

/// Answer to one chunk. [accepted] is false on 409 OFFSET_MISMATCH.
/// Either way, [nextOffset] is where the edge node wants the next byte.
class ChunkReply {
  const ChunkReply({required this.accepted, required this.nextOffset});

  final bool accepted;
  final int nextOffset;
}

/// Answer to `GET /v1/uploads/{id}/status`.
class StatusReply {
  const StatusReply({required this.state, required this.nextOffset});

  final UploadState state;
  final int nextOffset;
}

/// The edge node's endpoints, one method each. No decisions are made here:
/// what to do with an answer is up to the uploader.
///
/// Network failures come out as [IOException] (SocketException, HttpException).
class UploadApi {
  UploadApi(this.connection, {HttpClient? client})
    : _client = client ?? pinnedHttpClient(connection.fingerprint) {
    _client.connectionTimeout = const Duration(seconds: 5);
  }

  final EdgeConnection connection;
  final HttpClient _client;

  /// Without a byte moving for this long, the connection counts as lost. A cut
  /// Wi-Fi link often gives no error at all, so the phone has to notice itself.
  static const _stallLimit = Duration(seconds: 8);

  /// Checking the hash of a large video takes the edge node a while.
  static const _completeLimit = Duration(minutes: 3);

  /// Checks the address and then the pairing code, before any photo is sent.
  /// The health check itself needs no code, so a second request tests the code
  /// by asking for an upload that does not exist: 404 means the code is right.
  Future<void> checkConnection(String requestId) async {
    final (status, json) = await _send('GET', Protocol.healthPath, requestId);
    if (status != HttpStatus.ok || json['status'] != 'ok') {
      throw EdgeApiException(status, null, 'This is not a Photo Bridge server');
    }
    final (codeStatus, codeJson) =
        await _send('GET', Protocol.statusPath('none'), requestId);
    if (codeStatus != HttpStatus.notFound) throw _error(codeStatus, codeJson);
  }

  /// Sends a file in one request, reading it from disk as it goes.
  Future<TransferResult> sendWhole(TransferItem item,
      {void Function(int bytes)? onSent}) async {
    final (status, json) = await _send(
      'POST',
      Protocol.photosPath,
      item.requestId,
      headers: {
        // Percent-encoded, because a header cannot hold every character.
        Protocol.hFilename: Uri.encodeComponent(item.name),
        Protocol.hSha256: item.sha256,
      },
      body: item.file.openRead(),
      length: item.size,
      onSent: onSent,
    );
    return switch (status) {
      HttpStatus.created => TransferResult.ok,
      HttpStatus.ok => TransferResult.duplicate,
      HttpStatus.unprocessableEntity => TransferResult.hashMismatch,
      _ => throw _error(status, json),
    };
  }

  Future<StartReply> start(StartUploadRequest body, String requestId) async {
    final bytes = utf8.encode(jsonEncode(body.toJson()));
    final (status, json) = await _send(
      'POST',
      Protocol.uploadsPath,
      requestId,
      body: Stream.value(bytes),
      length: bytes.length,
      contentType: ContentType.json,
    );
    return switch (status) {
      HttpStatus.ok when json['duplicate'] == true =>
        const StartReply.duplicate(),
      HttpStatus.ok || HttpStatus.created => StartReply.started(
        json['uploadId'] as String,
        json['nextOffset'] as int,
      ),
      _ => throw _error(status, json),
    };
  }

  Future<ChunkReply> putChunk(
    String uploadId,
    int offset,
    Uint8List bytes,
    String requestId, {
    void Function(int bytes)? onSent,
  }) async {
    final (status, json) = await _send(
      'PUT',
      Protocol.chunksPath(uploadId),
      requestId,
      query: {'offset': '$offset'},
      body: Stream.fromIterable(_pieces(bytes)),
      length: bytes.length,
      onSent: onSent,
    );
    return switch (status) {
      HttpStatus.ok => ChunkReply(
        accepted: true,
        nextOffset: json['nextOffset'] as int,
      ),
      HttpStatus.conflict => ChunkReply(
        accepted: false,
        nextOffset: json['nextOffset'] as int,
      ),
      _ => throw _error(status, json),
    };
  }

  Future<StatusReply> status(String uploadId, String requestId) async {
    final (status, json) =
        await _send('GET', Protocol.statusPath(uploadId), requestId);
    if (status != HttpStatus.ok) throw _error(status, json);
    return StatusReply(
      state: UploadState.fromWire(json['state'] as String),
      nextOffset: json['nextOffset'] as int,
    );
  }

  /// True if the edge node verified the file, false on a hash mismatch.
  Future<bool> complete(String uploadId, String requestId) async {
    final (status, json) = await _send(
      'POST',
      Protocol.completePath(uploadId),
      requestId,
      stallLimit: _completeLimit,
    );
    return switch (status) {
      HttpStatus.created => true,
      HttpStatus.unprocessableEntity => false,
      _ => throw _error(status, json),
    };
  }

  void close() => _client.close();

  /// Small pieces, so [_send] can see a chunk moving and count what was sent.
  static Iterable<Uint8List> _pieces(Uint8List bytes) sync* {
    const step = 64 << 10;
    for (var i = 0; i < bytes.length; i += step) {
      final end = i + step < bytes.length ? i + step : bytes.length;
      yield Uint8List.sublistView(bytes, i, end);
    }
  }

  /// One request and its answer. [onSent] is called for each piece of [body]
  /// when it is handed to the network.
  Future<(int, Map<String, dynamic>)> _send(
    String method,
    String path,
    String requestId, {
    Map<String, String>? query,
    Map<String, String> headers = const {},
    Stream<List<int>> body = const Stream.empty(),
    int length = 0,
    ContentType? contentType,
    void Function(int bytes)? onSent,
    Duration stallLimit = _stallLimit,
  }) async {
    final uri = connection.baseUri.replace(path: path, queryParameters: query);
    final req = await _client.openUrl(method, uri);
    req.headers.set(Protocol.hRequestId, requestId);
    if (connection.pairingToken case final token?) {
      req.headers.set(Protocol.hPairingToken, token);
    }
    headers.forEach(req.headers.set);
    req.headers.contentType = contentType ?? ContentType.binary;
    req.contentLength = length;

    const error = HttpException('The connection stopped responding');
    final stalled = Completer<Never>();
    Timer startTimer() => Timer(stallLimit, () {
          stalled.completeError(error);
          req.abort(error);
        });
    var timer = startTimer();

    Future<(int, String)> exchange() async {
      await req.addStream(body.map((piece) {
        if (stalled.isCompleted) throw error;
        timer.cancel(); // a piece moved, so start counting again
        timer = startTimer();
        onSent?.call(piece.length);
        return piece;
      }));
      final res = await req.close();
      return (res.statusCode, await utf8.decodeStream(res));
    }

    try {
      final (status, text) =
          await Future.any([exchange(), stalled.future]);
      final json = text.isEmpty ? null : jsonDecode(text);
      return (
        status,
        json is Map<String, dynamic> ? json : const <String, dynamic>{},
      );
    } finally {
      timer.cancel();
    }
  }

  EdgeApiException _error(int status, Map<String, dynamic> json) =>
      EdgeApiException(
        status,
        json['code'] as String?,
        '${json['error'] ?? 'no details'}',
      );
}
