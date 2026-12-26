import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:photo_bridge/desktop/hash_index.dart';

void main() {
  late Directory dir;
  final a = 'a' * 64, b = 'b' * 64, c = 'c' * 64;

  setUp(() async => dir = await Directory.systemTemp.createTemp('hash_index'));
  tearDown(() => dir.delete(recursive: true));

  Future<void> photo(HashIndex index, String hash, String name) async {
    await File(p.join(dir.path, name)).writeAsString(name);
    await index.add(hash, name);
  }

  test('half a line after a crash costs only that photo', () async {
    final index = HashIndex(dir);
    await index.load();
    await photo(index, a, 'පින්තූර 1.JPG');
    final file = File(p.join(dir.path, 'photo_bridge_index.txt'));
    // Cut inside a character: 0xE0 starts one that needs three bytes.
    await file.writeAsBytes([...'$b IMG_'.codeUnits, 0xE0],
        mode: FileMode.append);

    final next = HashIndex(dir);
    await next.load();
    expect(await next.hashes(), {a});
    await photo(next, c, 'IMG_3.JPG');

    final last = HashIndex(dir);
    await last.load();
    expect(await last.hashes(), {a, c});
  });
}
