import 'dart:io';

import 'package:path/path.dart' as p;

/// The folder of verified originals.
class PhotoStore {
  PhotoStore(this.directory);

  final Directory directory;

  // TODO: RUMETH - keep both photos when two different files share a name.
  //
  // WHY IT MATTERS
  // Phones reuse names: two phones, or one phone after a reset, both produce
  // IMG_0001.JPG. The version below deletes the first photo to make room for
  // the second, so the backup loses data. It also spoils the experiments: with
  // parallel uploads, bytes "received" no longer equal bytes stored.
  //
  // WHAT TO BUILD
  // Move [part] into [directory] under a name that is free, and return the
  // final file. The first IMG_0001.JPG keeps its name. You choose the name of
  // the next one.
  //
  // DECIDE
  //   1. The naming rule. "IMG_0001 (1).JPG" reads well, but needs a search for
  //      a free number. Part of the SHA-256 in the name needs no search, but is
  //      ugly (you would have to pass the hash in).
  //   2. How to stay correct when four uploads finish together. Dart runs one
  //      piece of code at a time, but every `await` lets another upload run. If
  //      you ask "is this name free?", await the answer, then rename, another
  //      upload can take the name in between. Two ways out:
  //        - Claim the name in one step: File.create(exclusive: true) fails if
  //          the file exists, so only one upload can win. Then rename over it.
  //        - Let one call in at a time, the way EdgeServer._logQueue does.
  //
  // PLATFORM NOTE
  // Windows and macOS normally treat IMG_1.jpg and img_1.JPG as the same file.
  // Linux does not. Asking the file system is safer than comparing strings.
  //
  // CHECK
  //   flutter test test/desktop/photo_store_test.dart
  Future<File> store(File part, String name) async {
    final dest = File(p.join(directory.path, name));
    if (await dest.exists()) await dest.delete(); // loses the older photo
    return part.rename(dest.path);
  }
}
