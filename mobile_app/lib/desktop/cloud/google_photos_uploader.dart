import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'cloud_queue.dart';

/// Uploads to Google Photos in two steps: send the bytes and get an upload
/// token, then create a media item from the token.
///
/// Rules checked on 2026-12-26 at developers.google.com/photos/library/guides
/// (upload-media, best-practices, api-limits-quotas).
class GooglePhotosUploader implements CloudUploader {
  GooglePhotosUploader({
    required this.accessToken,
    Uri? baseUri,
    HttpClient? client,
  })  : _base = baseUri ?? Uri.parse('https://photoslibrary.googleapis.com'),
        _client = client ?? HttpClient()
          ..connectionTimeout = const Duration(seconds: 30);

  /// A valid OAuth token with the photoslibrary.appendonly scope, refreshed if
  /// needed. Provided by `GoogleSignIn`.
  final Future<String> Function() accessToken;

  final Uri _base;
  final HttpClient _client;

  /// Tokens of files whose second step failed, so that a retry does not send a
  /// large video again. Google accepts a token for one day.
  final Map<String, (String, DateTime)> _uploadTokens = {};
  static const _tokenLifetime = Duration(hours: 20);

  @override
  Future<void> upload(File file) async {
    final saved = _uploadTokens[file.path];
    final String token;
    if (saved != null &&
        DateTime.now().difference(saved.$2) < _tokenLifetime) {
      token = saved.$1;
    } else {
      token = await _sendBytes(file);
      _uploadTokens[file.path] = (token, DateTime.now());
    }

    try {
      await _createItem(token, p.basename(file.path));
    } on CloudUploadException catch (e) {
      if (e.permanent) _uploadTokens.remove(file.path); // may be the token
      rethrow;
    }
    _uploadTokens.remove(file.path);
  }

  /// Breaks off the upload in progress, which then fails as temporary.
  void close() {
    _closed = true;
    _client.close(force: true);
  }

  bool _closed = false;

  Future<String> _sendBytes(File file) async {
    final req = await _post('/v1/uploads', ContentType.binary);
    req.headers.set('X-Goog-Upload-Protocol', 'raw');
    final mime = _mimeTypes[p.extension(file.path).toLowerCase()];
    if (mime != null) req.headers.set('X-Goog-Upload-Content-Type', mime);
    req.contentLength = await file.length();
    await req.addStream(file.openRead());
    return _answer(req);
  }

  Future<void> _createItem(String token, String name) async {
    final req = await _post('/v1/mediaItems:batchCreate', ContentType.json);
    req.write(jsonEncode({
      'newMediaItems': [
        {
          'simpleMediaItem': {'fileName': name, 'uploadToken': token},
        },
      ],
    }));
    final json = jsonDecode(await _answer(req)) as Map<String, dynamic>;

    // The request can succeed while the item inside it failed.
    final result = (json['newMediaItemResults'] as List).single as Map;
    final status = result['status'] as Map?;
    final code = status?['code'] as int? ?? 0;
    if (code == 0) return;
    final message = 'Google Photos refused the item: ${status!['message']}';
    throw _temporaryCodes.contains(code)
        ? CloudUploadException.temporary(message)
        : CloudUploadException.permanent(message);
  }

  /// google.rpc.Code: DEADLINE_EXCEEDED, RESOURCE_EXHAUSTED, ABORTED, INTERNAL,
  /// UNAVAILABLE.
  static const _temporaryCodes = {4, 8, 10, 13, 14};

  Future<HttpClientRequest> _post(String path, ContentType type) async {
    final token = await accessToken();
    if (_closed) throw const CloudUploadException.temporary('Stopped');
    final req = await _client.postUrl(_base.replace(path: path));
    req.headers
      ..set(HttpHeaders.authorizationHeader, 'Bearer $token')
      ..contentType = type;
    return req;
  }

  /// The body of a successful answer. Without the time limit, a connection that
  /// goes silent would hold up the queue forever.
  Future<String> _answer(HttpClientRequest req) async {
    const limit = Duration(minutes: 2);
    final res = await req.close().timeout(limit);
    final body = await utf8.decodeStream(res).timeout(limit);
    final status = res.statusCode;
    if (status >= 200 && status < 300) return body;

    final message = 'Google Photos answered $status';
    throw switch (status) {
      HttpStatus.tooManyRequests => CloudUploadException.temporary(message,
          minimumDelay: const Duration(seconds: 30)),
      // 401: the token expired on the way. The next try asks for a new one.
      HttpStatus.unauthorized ||
      HttpStatus.requestTimeout ||
      >= 500 =>
        CloudUploadException.temporary(message),
      _ => CloudUploadException.permanent(message),
    };
  }

  static const _mimeTypes = {
    '.jpg': 'image/jpeg',
    '.jpeg': 'image/jpeg',
    '.png': 'image/png',
    '.gif': 'image/gif',
    '.webp': 'image/webp',
    '.heic': 'image/heic',
    '.mp4': 'video/mp4',
    '.m4v': 'video/x-m4v',
    '.mov': 'video/quicktime',
    '.3gp': 'video/3gpp',
    '.mkv': 'video/x-matroska',
    '.avi': 'video/x-msvideo',
  };
}
