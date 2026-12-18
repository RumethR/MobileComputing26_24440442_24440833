// These tests describe the TODO in lib/mobile/transfer/chunked_uploader.dart.
// Tests that need the chunk loop fail until it is done.

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:photo_bridge/mobile/transfer/chunked_uploader.dart';
import 'package:photo_bridge/mobile/transfer/transfer_types.dart';
import 'package:photo_bridge/mobile/transfer/upload_api.dart';

import '../support/fake_edge_server.dart';

void main() {
  late Directory dir;
  late FakeEdgeServer server;
  late UploadApi api;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('chunked_test');
    server = FakeEdgeServer();
    await server.start();
    api = UploadApi(EdgeConnection(baseUri: server.baseUri));
  });

  tearDown(() async {
    api.close();
    await server.stop();
    await dir.delete(recursive: true);
  });

  Future<(TransferItem, List<int>)> item(int size) async {
    final bytes = [for (var i = 0; i < size; i++) i * 7 % 251];
    final file = await File(p.join(dir.path, 'video.mov')).writeAsBytes(bytes);
    return (
      TransferItem(
          file: file,
          name: 'video.mov',
          size: size,
          sha256: '${sha256.convert(bytes)}',
          requestId: 'r1'),
      bytes
    );
  }

  const limit = Timeout(Duration(seconds: 10));

  // Sizes in bytes, not MB, to keep the tests fast. The loop is the same.
  for (final chunkSize in [1, 7, 100, 1000]) {
    test('a 100-byte file arrives intact in chunks of $chunkSize', () async {
      final (file, bytes) = await item(100);
      final outcome =
          await ChunkedUploader(api, chunkSize: chunkSize).upload(file);
      expect(outcome.result, TransferResult.ok, reason: outcome.message);
      expect(server.received, bytes);
      expect(outcome.bytesSent, 100);
      expect(server.chunkLengths, hasLength((100 / chunkSize).ceil()));
    }, timeout: limit);
  }

  test('an empty file needs no chunks', () async {
    final (file, _) = await item(0);
    final outcome = await ChunkedUploader(api, chunkSize: 10).upload(file);
    expect(outcome.result, TransferResult.ok);
    expect(server.chunkLengths, isEmpty);
  }, timeout: limit);

  test('sending starts where the edge node says, not at zero', () async {
    final (file, bytes) = await item(100);
    server.received.addAll(bytes.take(35));
    final outcome = await ChunkedUploader(api, chunkSize: 10).upload(file);
    expect(outcome.result, TransferResult.ok);
    expect(server.received, bytes);
    expect(outcome.bytesSent, 65);
  }, timeout: limit);

  test('after a 409 the chunk is sent again and counted twice', () async {
    final (file, bytes) = await item(100);
    server.rejectChunks = 1;
    final outcome = await ChunkedUploader(api, chunkSize: 10).upload(file);
    expect(outcome.result, TransferResult.ok);
    expect(server.received, bytes);
    expect(outcome.bytesSent, 110);
  }, timeout: limit);

  test('an edge node that never moves forward ends in a failure', () async {
    final (file, _) = await item(100);
    server.stuck = true;
    final outcome = await ChunkedUploader(api, chunkSize: 10).upload(file);
    expect(outcome.result, TransferResult.failed);
  }, timeout: limit);

  test('a cut connection reports the bytes sent so far', () async {
    final (file, _) = await item(100);
    server.cutAfterChunks = 3;
    final outcome = await ChunkedUploader(api, chunkSize: 10).upload(file);
    expect(outcome.result, TransferResult.failed);
    // Whether the chunk in flight counts is your decision.
    expect(outcome.bytesSent, inInclusiveRange(30, 40));
  }, timeout: limit);

  test('progress only goes up and ends at the file size', () async {
    final (file, _) = await item(100);
    final seen = <int>[];
    await ChunkedUploader(api, chunkSize: 30)
        .upload(file, onProgress: (done, total) => seen.add(done));
    expect(seen, [30, 60, 90, 100]);
  }, timeout: limit);

  test('one request ID covers the whole file', () async {
    final (file, _) = await item(30);
    await ChunkedUploader(api, chunkSize: 10).upload(file);
    expect(server.requestIds, {'r1'});
  }, timeout: limit);

  test('a file the edge node already has is not sent', () async {
    final (file, _) = await item(100);
    server.duplicate = true;
    final outcome = await ChunkedUploader(api, chunkSize: 10).upload(file);
    expect(outcome.result, TransferResult.duplicate);
    expect(outcome.bytesSent, 0);
  });

  test('a hash mismatch is reported as such', () async {
    final (file, _) = await item(0);
    server.hashMatches = false;
    final outcome = await ChunkedUploader(api, chunkSize: 10).upload(file);
    expect(outcome.result, TransferResult.hashMismatch);
  });
}
