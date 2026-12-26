// Runs the experiment runner against the real edge node on this machine.
// A timer does the work of experiments/scripts/clear_between_runs.ps1.

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:photo_bridge/desktop/edge_server.dart';
import 'package:photo_bridge/mobile/experiment/experiment_plan.dart';
import 'package:photo_bridge/mobile/experiment/experiment_runner.dart';
import 'package:photo_bridge/mobile/transfer/client_log.dart';
import 'package:photo_bridge/mobile/transfer/retry.dart';
import 'package:photo_bridge/mobile/transfer/transfer_settings.dart';
import 'package:photo_bridge/mobile/transfer/transfer_types.dart';

const _logName = 'm1_phone_log.csv';

void main() {
  late Directory root;
  late Directory storage;
  late EdgeServer server;
  late HttpServer front;
  late Timer clearer;
  late List<(String, File)> files;

  /// Answers this many chunks with an error instead of passing them on.
  var refuseChunks = 0;

  /// Cuts the connection of this many chunks.
  var cutChunks = 0;
  var clears = 0;

  setUp(() async {
    refuseChunks = cutChunks = clears = 0;
    root = await Directory.systemTemp.createTemp('experiment_runner');
    storage = Directory(p.join(root.path, 'storage'));
    // A free port, because the real edge node may be running on this machine.
    final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = probe.port;
    await probe.close();
    server = EdgeServer(
      storageDir: storage.path,
      resultsDir: p.join(root.path, 'results'),
      pairingToken: '012345',
    );
    await server.start(port: port);

    final client = HttpClient();
    front = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    front.listen((req) async {
      if (req.uri.path.endsWith('/chunks') && refuseChunks > 0) {
        refuseChunks--;
        await req.drain<void>();
        req.response.statusCode = 500;
        await req.response.close();
        return;
      }
      if (req.uri.path.endsWith('/chunks') && cutChunks > 0) {
        cutChunks--;
        await req.drain<void>();
        (await req.response.detachSocket(writeHeaders: false)).destroy();
        return;
      }
      final out = await client.openUrl(
        req.method,
        req.uri.replace(scheme: 'http', host: '127.0.0.1', port: port),
      );
      req.headers.forEach((name, values) {
        if (name != 'host') out.headers.set(name, values);
      });
      out.contentLength = req.contentLength;
      await out.addStream(req);
      final answer = await out.close();
      req.response.statusCode = answer.statusCode;
      req.response.headers.contentType = answer.headers.contentType;
      await req.response.addStream(answer);
      await req.response.close();
    });

    final random = Random(1);
    files = [
      for (var i = 0; i < 3; i++)
        (
          'video_$i.mov',
          await File(
            p.join(root.path, 'video_$i.mov'),
          ).writeAsBytes(List.generate(700000 + i, (_) => random.nextInt(256))),
        ),
    ];

    clearer = Timer.periodic(const Duration(milliseconds: 20), (_) {
      final log = File(p.join(storage.path, _logName));
      try {
        if (!log.existsSync() || log.lengthSync() == 0) return;
        for (final f in storage.listSync().whereType<File>()) {
          if (RegExp(r'\.(mov|jpg|png|JPG)$|_times\.csv$').hasMatch(f.path)) {
            f.deleteSync();
          }
        }
        log.renameSync(p.join(root.path, 'results', _logName));
        clears++;
      } on FileSystemException {
        // Still being written: the next tick tries again.
      }
    });
  });

  tearDown(() async {
    clearer.cancel();
    await front.close(force: true);
    await server.stop();
    await root.delete(recursive: true);
  });

  const small = ExperimentRun(
    TransferSettings(
      mode: UploadMode.chunked,
      chunkSize: 256 << 10,
      parallel: 1,
    ),
  );
  const large = ExperimentRun(
    TransferSettings(mode: UploadMode.chunked, chunkSize: 1 << 20, parallel: 2),
  );

  ExperimentRunner runner(List<ExperimentRun> plan) => ExperimentRunner(
    connection: EdgeConnection(
      baseUri: Uri.parse('http://127.0.0.1:${front.port}'),
      pairingToken: '012345',
    ),
    files: files,
    experiment: Experiment(id: 'm1', plan: plan),
    directory: root,
    pause: const Duration(milliseconds: 10),
    poll: const Duration(milliseconds: 20),
    retry: const RetryPolicy(delays: [Duration(milliseconds: 10)]),
  );

  /// The rows the computer has at the end, without the header.
  List<List<String>> savedLog() {
    final lines = File(p.join(root.path, 'results', _logName))
        .readAsLinesSync();
    expect(lines.first, ClientLog.header);
    return [for (final line in lines.skip(1)) line.split(',')];
  }

  test('the M1 plan is the run sheet', () {
    final sheet = File('../experiments/m1_auto_run_sheet.csv')
        .readAsLinesSync();
    expect(
      [
        for (final ExperimentRun(settings: s) in m1.plan)
          '${s.mode.name},${s.chunkSize},${s.parallel}',
      ],
      [
        for (final line in sheet.skip(1))
          line.split(',').sublist(3, 6).join(','),
      ],
    );
  });

  test(
    'every run sends every file completely, in the order of the plan',
    () async {
      final r = runner([small, large, small]);
      await r.run();

      expect(r.status, startsWith('Finished'));
      final rows = savedLog();
      expect(rows, hasLength(9));
      expect(
        [for (final row in rows) row[4]],
        [
          ...List.filled(3, '${256 << 10}'),
          ...List.filled(3, '${1 << 20}'),
          ...List.filled(3, '${256 << 10}'),
        ],
      );
      for (final row in rows) {
        expect(row[8], 'ok');
        expect(row[9], row[2], reason: 'nothing was skipped or continued');
      }
      expect({for (final row in rows) row[0]}, hasLength(9));
      expect(clears, 5); // at the start, after the warm-up, after each run
      expect(await r.openRuns(), isEmpty);
    },
  );

  test('a failed run stays in the log and is repeated at the end', () async {
    final r = runner([small, large]);
    // Refuses the first measured chunk, which comes after the warm-up.
    r.addListener(() {
      if (r.status.startsWith('Run 1') && r.results.isEmpty) refuseChunks = 1;
    });
    await r.run();

    final rows = savedLog();
    expect(rows, hasLength(9));
    expect(rows.where((row) => row[8] == 'failed'), hasLength(1));
    expect(rows.last[4], '${256 << 10}');
    for (final row in rows.skip(3)) {
      expect(row[8], 'ok');
      expect(row[9], row[2], reason: 'the failed upload was not continued');
    }
    expect(r.results, hasLength(3));
    expect(r.results.first, contains('not valid'));
  });

  test('the second batch does not repeat the first', () async {
    final r = runner([small, large]);
    await r.run(first: 1);
    expect(await r.openRuns(), [1]);
    await r.run();
    expect(
      [for (final row in savedLog()) row[4]],
      [...List.filled(3, '${256 << 10}'), ...List.filled(3, '${1 << 20}')],
    );
  });

  test('M3: only a run that was cut and continued is valid', () async {
    files = [files.first];
    final r = ExperimentRunner(
      connection: EdgeConnection(
        baseUri: Uri.parse('http://127.0.0.1:${front.port}'),
        pairingToken: '012345',
      ),
      files: files,
      experiment: Experiment(id: 'm1', plan: [small, small], expectCut: true),
      directory: root,
      pause: const Duration(milliseconds: 10),
      poll: const Duration(milliseconds: 20),
      retry: const RetryPolicy(delays: [Duration(milliseconds: 10)]),
    );
    // The first try of run 2 is not cut.
    r.addListener(() {
      final cut = r.status.startsWith('Run 1') || r.results.length == 2;
      if (r.status.startsWith('Run') && cut) cutChunks = 1;
    });
    await r.run();
    expect(
      [for (final line in r.results) line.contains(': valid')],
      [true, false, true],
    );
    expect(savedLog().map((row) => row[8]), everyElement('ok'));
  });

  test('M2: videos, copies and an odd photo are left out', () async {
    final random = Random(2);
    final photo = [
      for (var i = 0; i < 3; i++)
        await File(p.join(root.path, 'photo_$i.jpg'))
            .writeAsBytes(List.generate(1000, (_) => random.nextInt(256))),
    ];
    final r = ExperimentRunner(
      connection: EdgeConnection(
        baseUri: Uri.parse('http://127.0.0.1:${front.port}'),
        pairingToken: '012345',
      ),
      files: [
        files.first,
        ('a.jpg', photo[0]),
        ('copy of a.JPG', photo[0]),
        ('b.png', photo[1]),
        ('c.jpg', photo[2]),
      ],
      experiment: Experiment(
        id: 'm1',
        timed: true,
        photosOnly: true,
        plan: [
          small,
          ExperimentRun(small.settings, stored: Stored.everything),
        ],
      ),
      directory: root,
      pause: const Duration(milliseconds: 10),
      poll: const Duration(milliseconds: 20),
    );
    await r.run();
    expect(r.results, everyElement(contains(': valid')));
    expect(
      [for (final row in savedLog()) '${row[1]} ${row[8]}'],
      ['a.jpg ok', 'b.png ok', 'a.jpg duplicate', 'b.png duplicate'],
    );
  });

  test('the second M1 batch takes only the videos of the first', () {
    expect(m1.wants('IMG_3476.mov'), isTrue);
    expect(m1.wants('IMG_3621.mov'), isFalse);
    expect(m2.wants('IMG_3476.mov'), isFalse);
    expect(m2.wants('IMG_0001.HEIC'), isTrue);
  });

  test('after a restart only the open runs are done', () async {
    final first = runner([small, large]);
    File(p.join(root.path, '$_logName.open.json')).writeAsStringSync('[1]');
    expect(await first.openRuns(), [1]);
    await first.run();
    expect({for (final row in savedLog()) row[4]}, {'${1 << 20}'});

    await first.startOver();
    expect(await first.openRuns(), [0, 1]);
  });
}
