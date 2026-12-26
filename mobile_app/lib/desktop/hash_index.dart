import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Remembers which photos are stored, by the SHA-256 of their content. The
/// phone uses it to skip them, and the edge node to store nothing twice.
///
/// It is a text file next to the photos, with one `<hash> <filename>` line per
/// photo. Adding a photo appends one line, so 500 photos do not mean writing
/// the whole list 500 times.
class HashIndex {
  HashIndex(this.directory);

  final Directory directory;
  final Map<String, String> _names = {}; // hash -> filename

  File get _file => File(p.join(directory.path, 'photo_bridge_index.txt'));
  File _photo(String name) => File(p.join(directory.path, name));

  static final _line = RegExp(r'^([0-9a-f]{64}) (.+)$');

  /// Reads what an earlier run left behind. Call once, before serving requests.
  Future<void> load() async {
    _names.clear();
    if (!await _file.exists()) return;
    // A crash can cut the last line in half, even inside a character.
    final text = utf8.decode(await _file.readAsBytes(), allowMalformed: true);
    for (final line in const LineSplitter().convert(text)) {
      if (_line.firstMatch(line) case final m?) _names[m[1]!] = m[2]!;
    }
    // Write it again, so that half a line is gone before the next one is added.
    final known = await hashes();
    _names.removeWhere((hash, _) => !known.contains(hash));
    final tmp = File('${_file.path}.tmp');
    await tmp.writeAsString(
        [for (final e in _names.entries) '${e.key} ${e.value}\n'].join(),
        flush: true);
    await tmp.rename(_file.path);
  }

  /// Whether the photo is stored. The file is looked up as well: if somebody
  /// deleted it by hand, the phone must send it again.
  Future<bool> has(String hash) async {
    final name = _names[hash];
    return name != null && await _photo(name).exists();
  }

  Future<Set<String>> hashes() async => {
        for (final hash in [..._names.keys])
          if (await has(hash)) hash,
      };

  Future<void> add(String hash, String name) async {
    _names[hash] = name;
    await _file.writeAsString('$hash $name\n',
        mode: FileMode.append, flush: true);
  }

  /// Deletes the photos in the index and the index itself, and returns how many
  /// photos that were. Other files in the folder are not touched.
  Future<int> clear() async {
    final stored = await hashes();
    for (final hash in stored) {
      await _photo(_names[hash]!).delete();
      _names.remove(hash);
    }
    _names.clear();
    if (await _file.exists()) await _file.delete();
    return stored.length;
  }
}
