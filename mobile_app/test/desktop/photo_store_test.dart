// These tests describe the TODO in lib/desktop/photo_store.dart.
// The collision tests fail until it is done.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:photo_bridge/desktop/photo_store.dart';

void main() {
  late Directory root;
  late Directory incoming;
  late PhotoStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('photo_store_test');
    incoming = await Directory(p.join(root.path, 'incoming')).create();
    store = PhotoStore(await Directory(p.join(root.path, 'storage')).create());
  });

  tearDown(() => root.delete(recursive: true));

  Future<File> part(String content) =>
      File(p.join(incoming.path, '$content.part')).writeAsString(content);

  Future<List<String>> storedContents() async => [
        await for (final f in store.directory.list())
          if (f is File) await f.readAsString(),
      ]..sort();

  test('a photo with a free name keeps that name', () async {
    final file = await store.store(await part('a'), 'IMG_0001.JPG');
    expect(p.basename(file.path), 'IMG_0001.JPG');
    expect(await storedContents(), ['a']);
  });

  test('a second photo with the same name does not replace the first',
      () async {
    final first = await store.store(await part('a'), 'IMG_0001.JPG');
    final second = await store.store(await part('b'), 'IMG_0001.JPG');
    expect(await first.readAsString(), 'a');
    expect(await second.readAsString(), 'b');
    expect(p.extension(second.path), '.JPG',
        reason: 'the desktop opens files by their extension');
  });

  test('names that differ only in upper and lower case are both kept',
      () async {
    await store.store(await part('a'), 'IMG_0001.JPG');
    await store.store(await part('b'), 'img_0001.jpg');
    expect(await storedContents(), ['a', 'b']);
  });

  test('uploads that finish at the same moment are all kept', () async {
    final contents = [for (var i = 0; i < 20; i++) 'photo${i + 10}'];
    final parts = [for (final c in contents) await part(c)];
    await Future.wait([for (final f in parts) store.store(f, 'IMG_0001.JPG')]);
    expect(await storedContents(), contents);
  });
}
