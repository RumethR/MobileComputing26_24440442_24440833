import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:photo_bridge/desktop/cloud/cloud_queue.dart';

/// Fails each file as many times as the test asks for.
class FlakyUploader implements CloudUploader {
  final failures = <String, List<Exception>>{};
  final done = <String>[];
  int attempts = 0;

  @override
  Future<void> upload(File file) async {
    attempts++;
    final name = p.basename(file.path);
    final left = failures[name];
    if (left != null && left.isNotEmpty) throw left.removeAt(0);
    done.add(name);
  }
}

void main() {
  late Directory root;
  late FlakyUploader uploader;
  late CloudQueue queue;

  CloudQueue newQueue() => CloudQueue(
        storageDir: root,
        stateFile: File(p.join(root.path, 'queue.json')),
        uploader: uploader,
        delay: (_) => const Duration(milliseconds: 5),
      );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('queue_test');
    uploader = FlakyUploader();
    queue = newQueue();
  });

  tearDown(() async {
    await queue.stop();
    await root.delete(recursive: true);
  });

  Future<File> photo(String name) =>
      File(p.join(root.path, name)).writeAsString('bytes of $name');

  Future<void> until(bool Function() ready) async {
    for (var i = 0; i < 400 && !ready(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(ready(), isTrue, reason: 'timed out');
  }

  test('a failed upload is retried and the stored file stays as it was',
      () async {
    final file = await photo('a.jpg');
    uploader.failures['a.jpg'] = [
      const SocketException('no network'),
      const CloudUploadException.temporary('503'),
    ];
    await queue.start();
    await queue.add(file);
    await until(() => queue.items.isEmpty);
    expect(uploader.done, ['a.jpg']);
    expect(uploader.attempts, 3);
    expect(await file.readAsString(), 'bytes of a.jpg');
  });

  test('a file that waits for a retry does not hold up the others', () async {
    uploader.failures['a.jpg'] = [
      const CloudUploadException.temporary('429',
          minimumDelay: Duration(minutes: 1)),
    ];
    await queue.start();
    await queue.add(await photo('a.jpg'));
    await queue.add(await photo('b.jpg'));
    await until(() => uploader.done.contains('b.jpg'));
    expect(queue.items.single.name, 'a.jpg');
    expect(queue.items.single.attempts, 1);
  });

  test('a permanent error is kept and shown, not retried', () async {
    uploader.failures['a.txt'] = [const CloudUploadException.permanent('400')];
    await queue.start();
    await queue.add(await photo('a.txt'));
    await until(() => queue.items.single.failed);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(uploader.attempts, 1);
    expect(queue.items.single.error, '400');

    await queue.retryFailed();
    await until(() => queue.items.isEmpty);
    expect(uploader.done, ['a.txt']);
  });

  test('files still waiting survive a restart', () async {
    await queue.add(await photo('a.jpg')); // never started
    queue = newQueue();
    await queue.start();
    await until(() => queue.items.isEmpty);
    expect(uploader.done, ['a.jpg']);
  });

  test('a deleted file is reported and does not stop the queue', () async {
    final gone = await photo('gone.jpg');
    await gone.delete();
    await queue.start();
    await queue.add(gone);
    await queue.add(await photo('b.jpg'));
    await until(() => uploader.done.contains('b.jpg'));
    expect(queue.items.single.failed, isTrue);
  });

  test('after a sign-in, waiting files are tried at once', () async {
    uploader.failures['a.jpg'] = [
      const CloudUploadException.temporary('Sign in first',
          minimumDelay: Duration(hours: 1)),
    ];
    await queue.start();
    await queue.add(await photo('a.jpg'));
    await until(() => queue.items.single.attempts == 1);
    queue.retryNow();
    await until(() => queue.items.isEmpty);
    expect(uploader.done, ['a.jpg']);
  });

  test('clearing also empties the saved list, and makes no file if unused',
      () async {
    await queue.clear();
    expect(await queue.stateFile.exists(), isFalse);

    await queue.add(await photo('a.jpg'));
    await newQueue().clear(); // like after a restart with sending off
    queue = newQueue();
    await queue.start();
    expect(queue.items, isEmpty);
  });

  test('the delay doubles up to about an hour', () {
    expect(CloudQueue.backoff(1).inMilliseconds, inInclusiveRange(1000, 1250));
    expect(CloudQueue.backoff(4).inMilliseconds, inInclusiveRange(8000, 10000));
    expect(CloudQueue.backoff(500).inMinutes, inInclusiveRange(60, 75));
  });
}
