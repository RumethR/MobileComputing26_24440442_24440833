// These tests describe the TODO in lib/mobile/transfer/transfer_queue.dart.
// The tests about parallel uploads and failures fail until it is done.

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:photo_bridge/mobile/transfer/transfer_queue.dart';
import 'package:photo_bridge/mobile/transfer/transfer_types.dart';

/// Each upload stays open until the test ends it, so nothing depends on timing.
class ManualUploader implements FileUploader {
  final running = <String, Completer<TransferOutcome>>{};
  final started = <String>[];
  int mostAtOnce = 0;

  @override
  Future<TransferOutcome> upload(TransferItem item,
      {ProgressCallback? onProgress}) {
    started.add(item.name);
    final done = running[item.name] = Completer<TransferOutcome>();
    mostAtOnce = max(mostAtOnce, running.length);
    return done.future;
  }

  Future<void> finish(String name) async {
    running.remove(name)!
        .complete(TransferOutcome(TransferResult.ok, message: name));
    await pumpEventQueue();
  }

  Future<void> crash(String name) async {
    running.remove(name)!.completeError(const SocketException('cut'));
    await pumpEventQueue();
  }
}

List<TransferItem> items(int n) => [
      for (var i = 0; i < n; i++)
        TransferItem(
            file: File('f$i'),
            name: 'f$i',
            size: 1,
            sha256: 'h$i',
            requestId: 'r$i'),
    ];

void main() {
  const limit = Timeout(Duration(seconds: 10));
  late ManualUploader uploader;
  setUp(() => uploader = ManualUploader());

  for (final parallel in [1, 2, 4]) {
    test('with parallel = $parallel, exactly $parallel run at once', () async {
      final all = runTransfers(items(9), uploader, parallel: parallel);
      await pumpEventQueue();
      expect(uploader.running, hasLength(parallel));
      while (uploader.running.isNotEmpty) {
        await uploader.finish(uploader.running.keys.first);
      }
      expect((await all), hasLength(9));
      expect(uploader.mostAtOnce, parallel);
      expect(uploader.started.toSet(), hasLength(9),
          reason: 'every file is sent once');
      expect(uploader.started, hasLength(9));
    }, timeout: limit);
  }

  test('a slow video does not leave the other connection idle', () async {
    final all = runTransfers(items(5), uploader, parallel: 2);
    await pumpEventQueue();
    for (final name in ['f1', 'f2', 'f3', 'f4']) {
      expect(uploader.running.keys, containsAll(['f0', name]));
      await uploader.finish(name); // f0, the video, is still going
    }
    await uploader.finish('f0');
    await all;
  }, timeout: limit);

  test('outcomes come back in the order of the items', () async {
    final finished = <String>[];
    final all = runTransfers(items(3), uploader,
        parallel: 4, onOutcome: (item, _) => finished.add(item.name));
    await pumpEventQueue();
    for (final name in ['f2', 'f0', 'f1']) {
      expect(uploader.running.keys, contains(name));
      await uploader.finish(name);
    }
    expect([for (final o in await all) o.message], ['f0', 'f1', 'f2']);
    expect(finished, ['f2', 'f0', 'f1']);
  }, timeout: limit);

  test('an uploader that throws costs one file, not the whole sync', () async {
    final all = runTransfers(items(3), uploader, parallel: 1);
    // Attached now, so a failure is reported here and not as an unhandled error.
    final checked = expectLater(
        all.then((os) => [for (final o in os) o.result]),
        completion([
          TransferResult.ok,
          TransferResult.failed,
          TransferResult.ok,
        ]));
    await pumpEventQueue();
    await uploader.finish('f0');
    await uploader.crash('f1');
    if (uploader.running.containsKey('f2')) await uploader.finish('f2');
    await checked;
  }, timeout: limit);

  test('nothing to send finishes at once', () async {
    expect(await runTransfers([], uploader, parallel: 4), isEmpty);
  }, timeout: limit);
}
