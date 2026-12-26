// Guards the split between the two clients: the desktop build must not pull
// in mobile UI code, and the mobile build must not pull in the edge node.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

final _importPattern = RegExp(r'''^\s*(?:import|export)\s+['"]([^'"]+)['"]''',
    multiLine: true);

const _package = 'package:photo_bridge/';

/// The lib/ path that [target] points at when imported from [fromFile], or
/// null for Flutter, dart: and third-party packages.
String? libPathOf(String fromFile, String target) {
  if (target.startsWith(_package)) {
    return 'lib/${target.substring(_package.length)}';
  }
  if (target.contains(':')) return null;
  final from = fromFile.replaceAll(r'\', '/');
  return p.posix.normalize(p.posix.join(p.posix.dirname(from), target));
}

/// Every import in [files] that reaches a path in [forbidden].
List<String> violations(Iterable<File> files, List<String> forbidden) => [
      for (final f in files)
        for (final m in _importPattern.allMatches(f.readAsStringSync()))
          if (libPathOf(f.path, m.group(1)!) case final path?
              when forbidden.any(path.startsWith))
            '${f.path} imports $path',
    ];

List<File> dartFiles(String dir) => Directory(dir)
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) => f.path.endsWith('.dart'))
    .toList();

void main() {
  test('desktop code never imports mobile code', () {
    final files = [File('lib/main_desktop.dart'), ...dartFiles('lib/desktop')];
    expect(violations(files, ['lib/mobile/', 'lib/main_mobile']), isEmpty);
  });

  test('mobile code never imports desktop code', () {
    final files = [File('lib/main_mobile.dart'), ...dartFiles('lib/mobile')];
    expect(violations(files, ['lib/desktop/', 'lib/main_desktop']), isEmpty);
  });

  test('shared code imports neither side', () {
    expect(
        violations(dartFiles('lib/core'),
            ['lib/desktop/', 'lib/mobile/', 'lib/main_']),
        isEmpty);
  });

  test('package and relative imports are both resolved', () {
    const from = 'lib/desktop/edge_server.dart';
    expect(libPathOf(from, '../mobile/a.dart'), 'lib/mobile/a.dart');
    expect(libPathOf(from, '${_package}mobile/a.dart'), 'lib/mobile/a.dart');
    expect(libPathOf(from, 'dart:io'), isNull);
  });
}
