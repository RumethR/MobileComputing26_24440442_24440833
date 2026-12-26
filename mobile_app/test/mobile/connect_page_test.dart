import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_bridge/desktop/edge_server.dart';
import 'package:photo_bridge/mobile/mobile_home.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory root;
  late EdgeServer server;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('connect_test');
    server = EdgeServer(
        storageDir: '${root.path}/storage',
        resultsDir: '${root.path}/results',
        pairingToken: '012345');
    await server.start(port: 0);
  });

  tearDown(() async {
    await server.stop();
    await root.delete(recursive: true);
  });

  /// Fills in the form, taps Connect and waits for the real network answer.
  Future<void> connect(WidgetTester tester, String code) =>
      // Flutter's test binding blocks HttpClient, so it is given back here.
      HttpOverrides.runWithHttpOverrides(() async {
        tester.view.physicalSize = const Size(375, 667); // iPhone SE
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(const MobileHome());
        await tester.pump();
        final fields = find.byType(TextFormField);
        await tester.enterText(fields.at(0), '127.0.0.1');
        await tester.enterText(fields.at(1), '${server.port}');
        await tester.enterText(fields.at(2), code);
        await tester.runAsync(() async {
          await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
          await Future<void>.delayed(const Duration(seconds: 1));
        });
        await tester.pumpAndSettle();
      }, _RealHttp());

  testWidgets('the right code opens the photo picker', (tester) async {
    await connect(tester, '012345');
    expect(find.text('Choose photos'), findsOneWidget);
    expect(find.text('127.0.0.1'), findsOneWidget); // shown as connected
  });

  testWidgets('a wrong code is explained', (tester) async {
    await connect(tester, '999999');
    expect(find.textContaining('Wrong pairing code'), findsOneWidget);
  });

  testWidgets('a code of the wrong length is not sent', (tester) async {
    await connect(tester, '12');
    expect(find.textContaining('Enter the 6 digits'), findsOneWidget);
  });
}

class _RealHttp extends HttpOverrides {}
