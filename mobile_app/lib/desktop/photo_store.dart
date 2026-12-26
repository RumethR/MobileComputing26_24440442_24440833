import 'dart:io';

import 'package:path/path.dart' as p;

/// The folder of verified originals.
class PhotoStore {
  PhotoStore(this.directory);

  final Directory directory;

  /// Moves the verified [part] into [directory] and returns the final file.
  ///
  /// Phones reuse names, so a taken name gets a number: IMG_0001.JPG, then
  /// IMG_0001 (1).JPG. Nothing already stored is ever replaced.
  ///
  /// The name is claimed by creating an empty file with `exclusive: true`,
  /// which checks and creates in one step. Asking `exists()` first would let
  /// another upload take the name between the question and the rename. It also
  /// leaves the upper/lower case question to the file system, whose answer
  /// differs between Windows, macOS and Linux.
  Future<File> store(File part, String name) async {
    final claimed = await _claim(name);
    try {
      return await part.rename(claimed.path); // replaces the empty file
    } catch (_) {
      await claimed.delete(); // do not leave an empty file that looks stored
      rethrow;
    }
  }

  Future<File> _claim(String name) async {
    final stem = p.basenameWithoutExtension(name);
    final extension = p.extension(name);
    for (var n = 0;; n++) {
      final candidate = n == 0 ? name : '$stem ($n)$extension';
      try {
        return await File(p.join(directory.path, candidate))
            .create(exclusive: true);
      } on PathExistsException {
        // Taken: try the next number.
      }
    }
  }
}
