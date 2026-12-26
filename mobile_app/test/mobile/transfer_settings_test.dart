import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_bridge/mobile/image_picker.dart';
import 'package:photo_bridge/mobile/transfer/transfer_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('Auto switches to chunks at 8 MB', () {
    const auto = TransferSettings();
    expect(auto.shouldChunk(8 * 1024 * 1024 - 1), isFalse);
    expect(auto.shouldChunk(8 * 1024 * 1024), isTrue);
    expect(auto.copyWith(mode: UploadMode.whole).shouldChunk(1 << 30), isFalse);
    expect(auto.copyWith(mode: UploadMode.chunked).shouldChunk(1), isTrue);
  });

  test('a saved value that is no longer offered falls back', () async {
    SharedPreferences.setMockInitialValues({'transfer_parallel': 3});
    expect((await TransferSettings.load()).parallel, 1);
  });

  testWidgets('choices made in the sheet are still there after a restart',
      (tester) async {
    tester.view.physicalSize = const Size(375, 667); // iPhone 6s/7
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MaterialApp(home: ImagePickerPage()));
    await tester.tap(find.byTooltip('Transfer settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chunked'));
    await tester.tap(find.text('4 MB'));
    await tester.tap(find.text('2'));
    await tester.pumpAndSettle();

    final loaded = await TransferSettings.load();
    expect(loaded.mode, UploadMode.chunked);
    expect(loaded.chunkSize, 4 << 20);
    expect(loaded.parallel, 2);
  });
}
