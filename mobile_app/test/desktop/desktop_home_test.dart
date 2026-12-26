import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:photo_bridge/desktop/desktop_home.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Starts the real edge node on port 5000, so it must be free.
void main() {
  testWidgets('with TLS on, the desktop shows https and the fingerprint',
      (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final root = Directory.systemTemp.createTempSync('home_test');
    addTearDown(() => root.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues(
        {'base_dir': root.path, 'pairing_code': '012345'});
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
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse,
        reason: 'TLS is off unless somebody turns it on');

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    await tester.runAsync(() => tester.tap(find.text('Start Edge Node')));
    await waitFor(find.text('Server is running'));

    expect(find.text('012345'), findsOneWidget);
    expect(find.textContaining('https://'), findsWidgets);
    expect(find.textContaining(RegExp(r'^[0-9a-f]{64}$')), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull,
        reason: 'the setting cannot change while the server runs');

    await tester.runAsync(() => tester.tap(find.text('Stop Edge Node')));
    await waitFor(find.text('Server is stopped'));
  });
}
