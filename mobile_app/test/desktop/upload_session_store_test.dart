// The "recovery" group describes the TODO in
// lib/desktop/upload_session_store.dart and fails until it is done. It accepts
// both choices: keeping a half chunk, or cutting back to the last full chunk.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:photo_bridge/core/protocol.dart';
import 'package:photo_bridge/core/upload_models.dart';
import 'package:photo_bridge/desktop/edge_server.dart';
import 'package:photo_bridge/desktop/upload_session_store.dart';

void main() {
  late Directory root;
  late UploadSessionStore store;

  final content = [for (var i = 0; i < 100; i++) i];
  const chunk = 20;
  const request = StartUploadRequest(
      filename: 'video.mov', fileSize: 100, sha256: 'abc', chunkSize: chunk);

  setUp(() async {
    root = await Directory.systemTemp.createTemp('session_test');
    store = UploadSessionStore(Directory(p.join(root.path, 'incomplete')));
    await store.load();
  });

  tearDown(() => root.delete(recursive: true));

  Future<void> append(UploadSession s, int from, int to) => store
      .partFile(s)
      .writeAsBytes(content.sublist(from, to), mode: FileMode.append);

  /// An upload with two complete chunks stored.
  Future<UploadSession> twoChunksIn() async {
    final s = await store.openOrCreate(request);
    for (var i = 0; i < 2; i++) {
      await append(s, i * chunk, (i + 1) * chunk);
      await store.chunkStored(s, chunk);
    }
    return s;
  }

  /// What a restart of the edge node does.
  Future<UploadSession> restart(UploadSession s) async {
    store = UploadSessionStore(store.directory);
    await store.load();
    return store.byId(s.id)!;
  }

  test('the same file gets its unfinished upload back', () async {
    final s = await twoChunksIn();
    final again = await store.openOrCreate(request);
    expect(again.id, s.id);
    expect(again.committedOffset, 40);
  });

  test('two requests for the same file at once share one upload', () async {
    final both = await Future.wait(
        [store.openOrCreate(request), store.openOrCreate(request)]);
    expect(both[0].id, both[1].id);
  });

  test('a finished upload is not resumed', () async {
    final s = await twoChunksIn();
    await store.finish(s, UploadState.complete);
    expect((await store.openOrCreate(request)).id, isNot(s.id));
  });

  test('an upload survives a restart', () async {
    final s = await restart(await twoChunksIn());
    expect(s.committedOffset, 40);
    expect(s.bytesReceived, 40);
  });

  group('recovery', () {
    /// True for any correct answer, whichever policy was chosen.
    Future<void> expectUsable(UploadSession s) async {
      final bytes = await store.partFile(s).readAsBytes();
      expect(s.committedOffset, bytes.length,
          reason: 'nextOffset must match the bytes on disk');
      expect(bytes, content.sublist(0, bytes.length));
    }

    test('a cut in the middle of a chunk loses at most that chunk', () async {
      final s = await twoChunksIn();
      await append(s, 40, 53);
      await store.chunkInterrupted(s, 13);
      await expectUsable(s);
      expect(s.committedOffset, inInclusiveRange(40, 53));
      expect(s.bytesReceived, 53, reason: 'received bytes count even if dropped');
    });

    test('the same holds when the edge node itself stopped', () async {
      var s = await twoChunksIn();
      await append(s, 40, 53);
      s = await restart(s);
      await expectUsable(s);
      expect(s.committedOffset, inInclusiveRange(40, 53));
    });

    test('bytes that never reached the disk are asked for again', () async {
      var s = await twoChunksIn();
      await store.partFile(s).writeAsBytes(content.sublist(0, 31));
      s = await restart(s);
      await expectUsable(s);
      expect(s.committedOffset, inInclusiveRange(20, 31));
    });

    test('a missing .part file means starting from zero', () async {
      var s = await twoChunksIn();
      await store.partFile(s).delete();
      s = await restart(s);
      expect(s.committedOffset, 0);
      await expectUsable(s);
    });

    test('a .part file longer than the photo is not trusted', () async {
      var s = await twoChunksIn();
      await store.partFile(s)
          .writeAsBytes([...content, 1, 2, 3], flush: true);
      s = await restart(s);
      await expectUsable(s);
    });

    test('after recovery the rest can be appended', () async {
      final s = await twoChunksIn();
      await append(s, 40, 53);
      await store.chunkInterrupted(s, 13);
      await append(s, s.committedOffset, 100);
      expect(await store.partFile(s).readAsBytes(), content);
    });
  });

  test('GET status reports where the upload stands', () async {
    final server = EdgeServer(
        storageDir: p.join(root.path, 'storage'),
        resultsDir: p.join(root.path, 'results'));
    await server.start(port: 0);
    addTearDown(server.stop);
    final s = await server.uploads.openOrCreate(request);

    final client = HttpClient();
    addTearDown(client.close);
    Future<(int, Object?)> get(String id) async {
      final req = await client.get(
          '127.0.0.1', server.port!, Protocol.statusPath(id));
      final res = await req.close();
      return (res.statusCode, jsonDecode(await utf8.decodeStream(res)));
    }

    final (status, body) = await get(s.id);
    expect(status, 200);
    expect(body, {
      'uploadId': s.id,
      'size': 100,
      'nextOffset': 0,
      'state': 'in_progress',
    });
    expect((await get('nope')).$1, 404);
  });
}
