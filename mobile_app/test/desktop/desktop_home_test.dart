import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:photo_bridge/core/protocol.dart';
import 'package:photo_bridge/desktop/desktop_home.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Starts the real edge node on port 5000, so it must be free.
void main() {
  final google = find.byKey(const Key('send_to_google'));

  /// Shows the desktop screen, with [settings] saved by an earlier run.
  Future<(Directory, Future<void> Function(Finder))> open(WidgetTester tester,
      [Map<String, Object> settings = const {}]) async {
    tester.view.physicalSize = const Size(900, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    HttpOverrides.global = null; // widget tests block HTTP otherwise
    final root = Directory.systemTemp.createTempSync('home_test');
    addTearDown(() => root.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues(
        {'base_dir': root.path, 'pairing_code': '012345', ...settings});
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => p.join(root.path, 'support'));

    /// Files and sockets need real time, which widget tests normally stop.
    Future<void> waitFor(Finder finder) async {
      for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
      expect(finder, findsWidgets);
    }

    await tester.pumpWidget(const MaterialApp(home: DesktopHome()));
    await tester.pumpAndSettle();
    await waitFor(find.text('Choose client file')); // the account is loaded
    return (root, waitFor);
  }

  /// Sends one photo like the phone does.
  Future<void> send() async {
    final client = HttpClient();
    final req = await client.post('127.0.0.1', 5000, Protocol.photosPath);
    req.headers
      ..set(Protocol.hRequestId, 'r1')
      ..set(Protocol.hFilename, 'a.jpg')
      ..set(Protocol.hSha256, '${sha256.convert([1, 2, 3])}')
      ..set(Protocol.hPairingToken, '012345');
    req.add([1, 2, 3]);
    final res = await req.close();
    await res.drain<void>();
    client.close();
    expect(res.statusCode, HttpStatus.created);
  }

  testWidgets('sending to Google Photos is off unless somebody turns it on',
      (tester) async {
    final (root, waitFor) = await open(tester);
    expect(tester.widget<SwitchListTile>(google).value, isFalse);
    await tester.runAsync(() => tester.tap(find.text('Start Edge Node')));
    await waitFor(find.text('Server is running'));
    expect(tester.widget<SwitchListTile>(google).onChanged, isNull,
        reason: 'the setting cannot change while the server runs');

    await tester.runAsync(send);
    await tester.pump();
    expect(find.textContaining('waiting,'), findsNothing);
    expect(File(p.join(root.path, 'google_photos_queue.json')).existsSync(),
        isFalse);
    await tester.runAsync(() => tester.tap(find.text('Stop Edge Node')));
    await waitFor(find.text('Server is stopped'));
  });

  testWidgets('a received photo waits for the sign-in, and clearing drops it',
      (tester) async {
    final (root, waitFor) =
        await open(tester, {'send_to_google_photos': true});
    await tester.runAsync(() => tester.tap(find.text('Start Edge Node')));
    await waitFor(find.text('Server is running'));

    await tester.runAsync(send);
    await waitFor(find.text('1 waiting, 0 failed'));
    await waitFor(find.text('Sign in to Google first'));

    await tester.tap(find.text('Delete received photos'));
    await tester.pumpAndSettle();
    await tester.runAsync(() => tester.tap(find.text('Delete')));
    await waitFor(find.text('Deleted 1 photos'));
    expect(find.textContaining('waiting,'), findsNothing);
    expect(
        File(p.join(root.path, 'google_photos_queue.json')).readAsStringSync(),
        '[]');

    // The queue runs again. The screen started the clearing, so in this test the
    // server needs its pumps to go on. A plain await would never end.
    var sent = false;
    await tester.runAsync(() async => send().then((_) => sent = true).ignore());
    for (var i = 0; i < 100 && !sent; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    expect(sent, isTrue, reason: 'the server still answers after clearing');
    await waitFor(find.text('1 waiting, 0 failed'));
    await tester.runAsync(() => tester.tap(find.text('Stop Edge Node')));
    await waitFor(find.text('Server is stopped'));
  });
}
