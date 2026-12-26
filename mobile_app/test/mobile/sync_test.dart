import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_bridge/mobile/sync_progress_view.dart';
import 'package:photo_bridge/mobile/transfer/sync_controller.dart';
import 'package:photo_bridge/mobile/transfer/sync_planner.dart';
import 'package:photo_bridge/mobile/transfer/transfer_types.dart';

TransferItem item(String name, String hash) => TransferItem(
    file: File(name), name: name, size: 1, sha256: hash, requestId: name);

/// Fails files whose name starts with "bad".
class InstantUploader implements FileUploader {
  @override
  Future<TransferOutcome> upload(TransferItem item,
          {ProgressCallback? onProgress}) async =>
      TransferOutcome(item.name.startsWith('bad')
          ? TransferResult.failed
          : TransferResult.ok);
}

void main() {
  test('files are skipped by content, not by name', () {
    final plan = planSync([
      item('IMG_1.JPG', 'stored'),
      item('IMG_2.JPG', 'new'),
      item('copy of IMG_2.JPG', 'new'),
      item('IMG_2.JPG', 'other'),
    ], {'stored'});
    expect([for (final i in plan.toSend) i.sha256], ['new', 'other']);
    expect([for (final i in plan.skipped) i.name],
        ['IMG_1.JPG', 'copy of IMG_2.JPG']);
  });

  testWidgets('a sync shows what was sent, skipped and failed',
      (tester) async {
    final logged = <TransferResult>[];
    final controller = SyncController(
        fetchManifest: () async => {'stored'}, uploader: InstantUploader());
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: SyncProgressView(controller: controller))));
    expect(find.text('Ready to send'), findsOneWidget);

    await controller.run(
        [item('a', 'stored'), item('b', 'x'), item('bad', 'y')],
        parallel: 1,
        onOutcome: (_, o) => logged.add(o.result));
    await tester.pump();

    expect(find.text('Finished'), findsOneWidget);
    expect(find.text('1 sent · 1 skipped · 1 failed'), findsOneWidget);
    expect(logged, hasLength(3), reason: 'the phone log has one row per file');
  });

  test('an unreachable edge node ends in the error phase', () async {
    final controller = SyncController(
        fetchManifest: () => throw const SocketException('no route'),
        uploader: InstantUploader());
    await controller.run([item('a', 'x')], parallel: 1);
    expect(controller.phase, SyncPhase.error);
  });
}
