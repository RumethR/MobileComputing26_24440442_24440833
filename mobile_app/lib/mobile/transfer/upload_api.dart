import 'dart:convert';
import 'dart:io';

import '../../core/protocol.dart';
import '../../core/upload_models.dart';
import 'transfer_types.dart';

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

/// The chunked upload endpoints, one method each. No decisions are made here:
/// what to do with an answer is up to the uploader.
///
/// Network failures come out as [IOException] (SocketException, HttpException).
class UploadApi {
  UploadApi(this.connection, {HttpClient? client})
    : _client = client ?? HttpClient();

  final EdgeConnection connection;
  final HttpClient _client;

  Future<StartReply> start(StartUploadRequest body, String requestId) async {
    final (status, json) = await _send(
      'POST',
      Protocol.uploadsPath,
      requestId,
      body: utf8.encode(jsonEncode(body.toJson())),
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
    List<int> bytes,
    String requestId,
  ) async {
    final (status, json) = await _send(
      'PUT',
      Protocol.chunksPath(uploadId),
      requestId,
      query: {'offset': '$offset'},
      body: bytes,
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

  /// True if the edge node verified the file, false on a hash mismatch.
  Future<bool> complete(String uploadId, String requestId) async {
    final (status, json) = await _send(
      'POST',
      Protocol.completePath(uploadId),
      requestId,
    );
    return switch (status) {
      HttpStatus.created => true,
      HttpStatus.unprocessableEntity => false,
      _ => throw _error(status, json),
    };
  }

  void close() => _client.close();

  Future<(int, Map<String, dynamic>)> _send(
    String method,
    String path,
    String requestId, {
    Map<String, String>? query,
    List<int> body = const [],
    ContentType? contentType,
  }) async {
    final uri = connection.baseUri.replace(path: path, queryParameters: query);
    final req = await _client.openUrl(method, uri);
    req.headers.set(Protocol.hRequestId, requestId);
    if (connection.pairingToken case final token?) {
      req.headers.set(Protocol.hPairingToken, token);
    }
    req.headers.contentType = contentType ?? ContentType.binary;
    req.contentLength = body.length;
    req.add(body);
    final res = await req.close();
    final text = await utf8.decodeStream(res);
    final json = text.isEmpty ? null : jsonDecode(text);
    return (
      res.statusCode,
      json is Map<String, dynamic> ? json : const <String, dynamic>{},
    );
  }

  EdgeApiException _error(int status, Map<String, dynamic> json) =>
      EdgeApiException(
        status,
        json['code'] as String?,
        '${json['error'] ?? 'no details'}',
      );
}
