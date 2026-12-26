import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_bridge/desktop/edge_server.dart';
import 'package:photo_bridge/desktop/tls_identity.dart';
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
  Future<void> connect(WidgetTester tester, String code,
          {bool tls = false, String? answer}) =>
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
        if (tls) await tester.tap(find.byType(Switch));
        await tester.pump();
        final button = find.widgetWithText(FilledButton, 'Connect');
        await tester.ensureVisible(button);
        await tester.runAsync(() async {
          await tester.tap(button);
          await Future<void>.delayed(const Duration(seconds: 1));
        });
        await tester.pumpAndSettle();
        if (answer == null) return;
        await tester.runAsync(() async {
          await tester.tap(find.text(answer));
          await tester.pump();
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

  group('with TLS', () {
    late TlsIdentity identity;

    setUp(() async {
      await server.stop();
      identity = await TlsIdentity.loadOrCreate(Directory('${root.path}/tls'));
      server = EdgeServer(
          storageDir: '${root.path}/storage',
          resultsDir: '${root.path}/results',
          pairingToken: '012345',
          tls: identity.context);
      await server.start(port: 0);
    });

    Future<String?> saved() async => (await SharedPreferences.getInstance())
        .getString('edge_fingerprint');

    testWidgets('a new certificate is shown, trusted and remembered',
        (tester) async {
      await connect(tester, '012345', tls: true);
      expect(find.text('Is this your computer?'), findsOneWidget);
      expect(find.text(identity.fingerprint), findsOneWidget);
      await tester.pumpWidget(const SizedBox());

      await connect(tester, '012345', tls: true, answer: 'It matches, trust');
      expect(find.text('Choose photos'), findsOneWidget);
      expect(await saved(), identity.fingerprint);
    });

    testWidgets('a certificate the user does not trust is not used',
        (tester) async {
      await connect(tester, '012345', tls: true, answer: 'Cancel');
      expect(find.textContaining('was not trusted'), findsOneWidget);
      expect(await saved(), isNull);
    });

    testWidgets('the trusted certificate is not asked about again',
        (tester) async {
      SharedPreferences.setMockInitialValues(
          {'edge_fingerprint': identity.fingerprint});
      await connect(tester, '012345', tls: true);
      expect(find.text('Choose photos'), findsOneWidget);
    });

    testWidgets('a changed certificate is pointed out', (tester) async {
      SharedPreferences.setMockInitialValues({'edge_fingerprint': '0' * 64});
      await connect(tester, '012345', tls: true, answer: 'Cancel');
      expect(await saved(), '0' * 64);
      expect(find.textContaining('was not trusted'), findsOneWidget);
    });
  });
}

class _RealHttp extends HttpOverrides {}
