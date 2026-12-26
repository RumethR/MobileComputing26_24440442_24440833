import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:photo_bridge/desktop/cloud/google_account_panel.dart';
import 'package:photo_bridge/desktop/cloud/google_sign_in.dart';

void main() {
  testWidgets('the panel leads from the client file to a cancelled sign-in',
      (tester) async {
    final root = Directory.systemTemp.createTempSync('panel_test');
    addTearDown(() => root.deleteSync(recursive: true));
    final account = GoogleSignIn(
        directory: Directory(p.join(root.path, 'google')),
        openBrowser: (_) async => true);
    addTearDown(account.dispose);

    /// Files and sockets need real time, which widget tests normally stop.
    Future<void> waitFor(Finder finder) async {
      for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      expect(finder, findsOneWidget);
    }

    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: GoogleAccountPanel(
                account: account,
                sending: false,
                onSendingChanged: (_) {},
                items: const [],
                onRetryFailed: () {}))));
    expect(find.text('Choose client file'), findsOneWidget);
    expect(find.text('Sign in to Google'), findsNothing);

    await tester.runAsync(() async {
      final file = File(p.join(root.path, 'c.json'));
      await file.writeAsString(jsonEncode({
        'installed': {'client_id': 'id1'},
      }));
      await account.useClientFile(file);
    });
    await tester.pump();
    await tester.runAsync(() => tester.tap(find.text('Sign in to Google')));
    await waitFor(find.text('Cancel'));
    await tester.runAsync(() => tester.tap(find.text('Cancel')));
    await waitFor(find.text('The sign-in was cancelled.'));
    expect(find.text('Sign in to Google'), findsOneWidget);
  });
}
