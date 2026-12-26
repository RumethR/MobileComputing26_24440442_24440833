// Merges the phone log and the edge node log, splits them into runs, and marks
// each run valid or not. It never changes the logs.
//
//   dart experiments/scripts/merge_logs.dart m1 --client=a.csv,b.csv \
//       --server=c.csv,d.csv --out=experiments/results/m1_runs.csv \
//       --sheet=experiments/m1_run_sheet.csv
//
// For m3, add --cuts=<cuts.csv> from cut_connection.ps1.
// For m2, add --sheet=<sheet> to take over the stopwatch times.
// --exclude=4,9 leaves out runs with a known problem (numbers from log_run).
import 'dart:io';

typedef Row = Map<String, String>;

/// Files of one run follow each other at once. Between two runs somebody has to
/// tap, so a longer silence than this starts a new run.
const _runGap = Duration(seconds: 2);

void main(List<String> args) {
  final options = {
    for (final a in args.where((a) => a.startsWith('--')))
      a.substring(2).split('=').first: a.substring(a.indexOf('=') + 1),
  };
  final kind = args.isEmpty ? '' : args.first;
  final known = {'client', 'server', 'out', 'sheet', 'cuts', 'exclude'};
  if (!['m1', 'm2', 'm3'].contains(kind) ||
      !['client', 'server', 'out'].every(options.containsKey) ||
      !options.keys.every(known.contains)) {
    stderr.writeln('Usage: dart merge_logs.dart m1|m2|m3 --client=<csv,...> '
        '--server=<csv,...> --out=<csv> [--sheet=<csv>] [--cuts=<csv>] '
        '[--exclude=<log_run,...>]');
    exit(64);
  }
  List<Row> read(String key) => [
        for (final path in (options[key] ?? '').split(','))
          if (path.isNotEmpty) ...parseCsv(File(path).readAsStringSync()),
      ];

  final server = <String, List<Row>>{};
  for (final r in read('server')) {
    server.putIfAbsent(r['request_id']!, () => []).add(r);
  }
  final runs = splitRuns(read('client'));
  if (runs.isEmpty) {
    stderr.writeln('The phone log has no rows.');
    exit(1);
  }
  final excluded = {
    for (final n in (options['exclude'] ?? '').split(','))
      if (n.isNotEmpty) int.parse(n),
  };
  final sheet = read('sheet');
  final out = switch (kind) {
    'm1' => mergeM1(runs, server, sheet, excluded),
    'm2' => mergeM2(runs, server, sheet, excluded),
    _ => mergeM3(runs, server, read('cuts'), excluded),
  };
  File(options['out']!).writeAsStringSync(toCsv(out));
  report(kind, out);
}

/// Orders the rows by start time and splits them where a new run begins.
List<List<Row>> splitRuns(List<Row> rows) {
  rows.sort((a, b) => _time(a, 'started_utc').compareTo(_time(b, 'started_utc')));
  final runs = <List<Row>>[];
  DateTime? lastEnd;
  for (final r in rows) {
    final started = _time(r, 'started_utc'), ended = _time(r, 'ended_utc');
    final fresh = runs.isEmpty ||
        started.difference(lastEnd!) > _runGap ||
        runs.last.any((o) =>
            o['filename'] == r['filename'] && o['bytes'] == r['bytes']) ||
        ['mode', 'parallel'].any((c) => runs.last.first[c] != r[c]);
    if (fresh) {
      runs.add([]);
      lastEnd = ended;
    }
    runs.last.add(r);
    if (ended.isAfter(lastEnd)) lastEnd = ended;
  }
  return runs;
}

/// What is wrong with one file that should have arrived. Empty means nothing.
List<String> _fileProblems(Row r, List<Row> arrived) {
  final good = arrived.where((s) => s['verified'] == 'true').toList();
  return [
    if (r['result'] != 'ok') 'phone result ${r['result']}',
    if (good.length != 1) '${good.length} verified rows in the edge node log',
    if (good.length == 1 && good.single['bytes'] != r['bytes'])
      'sizes differ between the logs',
    if (good.length == 1 && good.single['chunk_size'] != r['chunk_size'])
      'chunk sizes differ between the logs',
  ];
}

Map<String, Object> _common(int index, List<Row> run) {
  final start = run.map((r) => _time(r, 'started_utc')).reduce(_earlier);
  final end = run.map((r) => _time(r, 'ended_utc')).reduce(_later);
  return {
    'log_run': index + 1,
    'mode': run.first['mode']!,
    'chunk_size': run.map((r) => r['chunk_size']).toSet().join('/'),
    'parallel': run.first['parallel']!,
    'files': run.length,
    'bytes': _sum(run, 'bytes'),
    'started_utc': start.toIso8601String(),
    'ended_utc': end.toIso8601String(),
    'seconds': _seconds(end.difference(start)),
  };
}

int _received(List<Row> run, Map<String, List<Row>> server) => run.fold(
    0, (sum, r) => sum + _sum(server[r['request_id']] ?? [], 'bytes_received'));

/// The media set as sizes, because a picker can rename a file at every pick.
String _mediaSet(List<Row> run) =>
    (run.map((r) => int.parse(r['bytes']!)).toList()..sort()).join(' ');

/// The media set that most runs used.
String _usualSet(List<List<Row>> runs) {
  final count = <String, int>{};
  for (final run in runs) {
    count.update(_mediaSet(run), (n) => n + 1, ifAbsent: () => 1);
  }
  return count.entries.reduce((a, b) => b.value > a.value ? b : a).key;
}

List<Map<String, Object>> mergeM1(List<List<Row>> runs,
    Map<String, List<Row>> server, List<Row> sheet, Set<int> excluded) {
  final usual = _usualSet(runs);
  final open = [...sheet];
  return [
    for (final (i, run) in runs.indexed)
      () {
        final common = _common(i, run);
        final problems = {
          if (excluded.contains(i + 1)) 'excluded by hand',
          if (_mediaSet(run) != usual) 'not the usual media set',
          if (run.first['mode'] != 'chunked') 'mode is not chunked',
          if (run.any((r) => r['retries'] != '0')) 'connection was lost',
          // Less than the file means that an older upload was continued.
          if (run.any((r) => r['bytes_sent'] != r['bytes']))
            'the phone did not send each file exactly once',
          for (final r in run)
            ..._fileProblems(r, server[r['request_id']] ?? []),
        };
        // Only a valid run fills a row of the sheet, so a repeated run takes
        // the place of the one that failed.
        Row? planned;
        if (problems.isEmpty && sheet.isNotEmpty) {
          final at = open.indexWhere((s) =>
              s['chunk_size'] == common['chunk_size'] &&
              s['parallel'] == common['parallel']);
          if (at < 0) {
            problems.add('no open row in the run sheet');
          } else {
            planned = open.removeAt(at);
          }
        }
        final seconds = double.parse('${common['seconds']}');
        return {
          'sheet_run': planned?['run'] ?? '',
          'repeat': planned?['repeat'] ?? '',
          ...common,
          // 1 MB is 1,000,000 bytes.
          'mb_per_s': seconds == 0
              ? ''
              : ((common['bytes'] as int) / 1e6 / seconds).toStringAsFixed(3),
          'valid': problems.isEmpty,
          'reason': problems.join('; '),
        };
      }(),
  ];
}

List<Map<String, Object>> mergeM2(List<List<Row>> runs,
    Map<String, List<Row>> server, List<Row> sheet, Set<int> excluded) {
  final usual = _usualSet(runs);
  // The sheet has one line per run in the order they were done.
  final timed = sheet.length == runs.length;
  if (sheet.isNotEmpty && !timed) {
    stderr.writeln('The sheet has ${sheet.length} lines but the logs have '
        '${runs.length} runs, so the stopwatch times were left out.');
  }
  return [
    for (final (i, run) in runs.indexed)
      () {
        final sent = run.where((r) => r['result'] != 'duplicate').toList();
        final skipped = run.length - sent.length;
        final condition = switch (skipped) {
          0 => 'first',
          _ when skipped == run.length => 'repeat',
          _ when skipped * 2 == run.length => 'half',
          _ => 'unknown',
        };
        final planned = timed ? sheet[i]['condition'] : null;
        final problems = {
          if (excluded.contains(i + 1)) 'excluded by hand',
          if (_mediaSet(run) != usual) 'not the usual media set',
          if (condition == 'unknown') '$skipped of ${run.length} skipped',
          if (planned != null && planned != condition)
            'the sheet says $planned',
          if (sent.any((r) => r['retries'] != '0')) 'connection was lost',
          for (final r in sent)
            ..._fileProblems(r, server[r['request_id']] ?? []),
        };
        final common = _common(i, run)..remove('seconds');
        return {
          'condition': condition,
          ...common,
          'files_skipped': skipped,
          'bytes_skipped': (common['bytes'] as int) - _sum(sent, 'bytes'),
          'bytes_received': _received(run, server),
          'stopwatch_s': timed ? sheet[i]['stopwatch_s'] ?? '' : '',
          'valid': problems.isEmpty,
          'reason': problems.join('; '),
        };
      }(),
  ];
}

List<Map<String, Object>> mergeM3(List<List<Row>> runs,
    Map<String, List<Row>> server, List<Row> cuts, Set<int> excluded) {
  final usual = _usualSet(runs);
  return [
    for (final (i, run) in runs.indexed)
      () {
        final r = run.first;
        final arrived = server[r['request_id']] ?? [];
        final common = _common(i, run);
        // The script knows the upload by its ID (chunked) or request ID (whole).
        final ids = {
          r['request_id'],
          for (final s in arrived)
            if (s['upload_id']!.isNotEmpty) s['upload_id'],
        };
        final cut = cuts.where((c) => ids.contains(c['id'])).toList();
        final cutSeen = r['cut_utc']!, resumed = r['resumed_utc']!;
        final percent = cut.length == 1
            ? 100 * int.parse(cut.single['bytes_at_cut']!) /
                int.parse(r['bytes']!)
            : null;
        final problems = {
          if (excluded.contains(i + 1)) 'excluded by hand',
          if (run.length != 1) 'more than one file',
          if (_mediaSet(run) != usual) 'not the usual video',
          if (r['mode'] == 'auto') 'mode is auto',
          if (cutSeen.isEmpty || resumed.isEmpty) 'the phone saw no cut',
          if (r['mode'] == 'whole' &&
              !arrived.any((s) => s['verified'] == 'false'))
            'no edge node row for the attempt that was cut',
          if (cut.length != 1) '${cut.length} cuts recorded',
          if (percent != null && (percent < 45 || percent > 60))
            'cut at ${percent.toStringAsFixed(0)}%',
          ..._fileProblems(r, arrived),
        };
        final received = _received(run, server);
        return {
          ...common,
          'bytes_received': received,
          'bytes_resent': received - (common['bytes'] as int),
          'retries': r['retries']!,
          'cut_percent': percent?.toStringAsFixed(1) ?? '',
          // Both times are from the phone's clock.
          'noticed_to_resumed_s': cutSeen.isEmpty || resumed.isEmpty
              ? ''
              : _seconds(DateTime.parse(resumed)
                  .difference(DateTime.parse(cutSeen))),
          // Compares two clocks, so it is only as good as their agreement.
          'restored_to_resumed_s': cut.length != 1 || resumed.isEmpty
              ? ''
              : _seconds(DateTime.parse(resumed)
                  .difference(DateTime.parse(cut.single['restored_utc']!))),
          'valid': problems.isEmpty,
          'reason': problems.join('; '),
        };
      }(),
  ];
}

void report(String kind, List<Map<String, Object>> runs) {
  final valid = <String, int>{};
  for (final r in runs) {
    final key = switch (kind) {
      'm1' => 'chunk ${r['chunk_size']}, parallel ${r['parallel']}',
      'm2' => '${r['condition']}',
      _ => '${r['mode']}',
    };
    valid.update(key, (n) => n + (r['valid'] == true ? 1 : 0),
        ifAbsent: () => r['valid'] == true ? 1 : 0);
  }
  print('${runs.where((r) => r['valid'] == true).length} of ${runs.length} '
      'runs are valid.');
  for (final key in valid.keys.toList()..sort()) {
    print('  $key: ${valid[key]} valid');
  }
  for (final r in runs.where((r) => r['valid'] != true)) {
    print('  Not valid: log_run ${r['log_run']} (${r['started_utc']}): '
        '${r['reason']}');
  }
}

DateTime _time(Row r, String column) => DateTime.parse(r[column]!);
DateTime _earlier(DateTime a, DateTime b) => a.isBefore(b) ? a : b;
DateTime _later(DateTime a, DateTime b) => a.isAfter(b) ? a : b;
String _seconds(Duration d) => (d.inMicroseconds / 1e6).toStringAsFixed(3);
int _sum(List<Row> rows, String column) =>
    rows.fold(0, (sum, r) => sum + int.parse(r[column]!));

/// Reads CSV with quoted fields. Every row becomes a map from column to value.
List<Row> parseCsv(String text) {
  final rows = <List<String>>[];
  var row = <String>[], quoted = false;
  final field = StringBuffer();
  void endField() {
    row.add(field.toString());
    field.clear();
  }

  void endRow() {
    endField();
    if (row.length > 1 || row.single.isNotEmpty) rows.add(row);
    row = [];
  }

  text = text.replaceAll('\r\n', '\n').replaceFirst('\uFEFF', '');
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (quoted) {
      if (c != '"') {
        field.write(c);
      } else if (i + 1 < text.length && text[i + 1] == '"') {
        field.write(text[++i]);
      } else {
        quoted = false;
      }
    } else if (c == '"') {
      quoted = true;
    } else if (c == ',') {
      endField();
    } else if (c == '\n') {
      endRow();
    } else {
      field.write(c);
    }
  }
  if (field.isNotEmpty || row.isNotEmpty) endRow();
  if (rows.isEmpty) return [];
  final header = rows.first;
  return [
    for (final r in rows.skip(1))
      if (r.length == header.length)
        Map.fromIterables(header, r)
      else
        throw FormatException('A row has ${r.length} columns instead of '
            '${header.length}: ${r.join(',')}'),
  ];
}

String toCsv(List<Map<String, Object>> rows) => [
      rows.first.keys.join(','),
      for (final r in rows)
        r.values
            .map((v) => '$v'.contains(RegExp('[,"\n]'))
                ? '"${'$v'.replaceAll('"', '""')}"'
                : '$v')
            .join(','),
      '',
    ].join('\n');
