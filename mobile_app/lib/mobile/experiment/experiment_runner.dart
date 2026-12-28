import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../transfer/chunked_uploader.dart';
import '../transfer/client_log.dart';
import '../transfer/manifest_client.dart';
import '../transfer/prepare.dart';
import '../transfer/retry.dart';
import '../transfer/routing_uploader.dart';
import '../transfer/sync_controller.dart';
import '../transfer/transfer_types.dart';
import '../transfer/upload_api.dart';
import '../transfer/whole_uploader.dart';
import 'experiment_plan.dart';

/// Sends the same files once per run of an [Experiment], without anybody
/// tapping.
///
/// Every run goes through the same upload code as the send screen. Before a run
/// the computer has to be emptied. For that the phone sends its own log file.
/// experiments/scripts/clear_between_runs.ps1 waits for this file, deletes the
/// received photos and moves the log away. The run starts only when the
/// computer says that it stores nothing.
class ExperimentRunner extends ChangeNotifier {
  ExperimentRunner({
    required this.connection,
    required List<(String, File)> files,
    required this.experiment,
    required this.directory,
    this.pause = const Duration(seconds: 5),
    this.poll = const Duration(seconds: 1),
    this.retry = const RetryPolicy(),
  }) : files = [
         for (final f in files)
           if (experiment.wants(f.$1)) f,
       ];

  final EdgeConnection connection;

  /// The picked files that the experiment wants.
  final List<(String, File)> files;
  final Experiment experiment;
  List<ExperimentRun> get plan => experiment.plan;
  String get logName => '${experiment.id}_phone_log.csv';

  /// Where the phone log and the list of open runs are kept.
  final Directory directory;

  /// Rest before each run. merge_logs.dart needs more than two seconds of
  /// silence to see where a new run begins.
  final Duration pause;
  final Duration poll;
  final RetryPolicy retry;

  /// A run that keeps failing must not go on all night.
  static const _maxTries = 3;

  String status = 'Not started';
  final List<String> results = [];
  bool running = false;
  bool _disposed = false;

  File get _log => File(p.join(directory.path, logName));
  File get _times => File(p.join(directory.path, '${experiment.id}_times.csv'));
  File get _openRuns => File('${_log.path}.open.json');

  /// Positions in [plan] that still have to be done. A failed run is added
  /// again at the end. Kept on disk, so a stopped app can go on later.
  Future<List<int>> openRuns() async {
    if (!await _openRuns.exists()) {
      return [for (var i = 0; i < plan.length; i++) i];
    }
    final saved = (jsonDecode(await _openRuns.readAsString()) as List)
        .cast<int>();
    return [
      for (final i in saved)
        if (i < plan.length) i,
    ];
  }

  /// Forgets the progress. The old log is renamed, not deleted.
  Future<void> startOver() async {
    if (await _openRuns.exists()) await _openRuns.delete();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    for (final f in [_log, _times]) {
      if (await f.exists()) {
        await f.rename(
          p.join(directory.path, 'old_${stamp}_${p.basename(f.path)}'),
        );
      }
    }
  }

  /// Does the open runs. With [first], only those among the first [first] of
  /// the plan, so the rest can follow later.
  Future<void> run({int? first}) async {
    if (running) return;
    running = true;
    results.clear();
    try {
      final open = await openRuns();
      final tries = <int, int>{};
      final prepared = _choose(await _prepare(files));

      // Not measured. It also finishes any upload that an earlier attempt left
      // half done, because a measured run would continue it and look faster.
      await _emptyComputer();
      _show('Warm-up, not measured');
      await _sendUntilStored(prepared);

      bool wanted(int index) => first == null || index < first;
      while (open.any(wanted)) {
        final index = open.removeAt(open.indexWhere(wanted));
        final run = plan[index];
        final label = 'Run ${index + 1}: $run';
        switch (run.stored) {
          case Stored.nothing:
            await _emptyComputer();
          case Stored.half:
            await _sendUntilStored(prepared);
            await _halveComputer(prepared.length);
          case Stored.everything:
            await _sendUntilStored(prepared);
        }
        await Future<void>.delayed(pause);
        _show(
          '$label (${prepared.length} files, '
          '${open.where(wanted).length} runs left after this)',
        );
        final watch = Stopwatch()..start();
        final valid = await _measure(prepared, run);
        final seconds = (watch.elapsedMilliseconds / 1000).toStringAsFixed(3);
        if (experiment.timed) await _saveTime(index, run, seconds);

        if (valid) {
          results.add('$label: valid, $seconds s');
        } else {
          final count = tries[index] = (tries[index] ?? 0) + 1;
          final again = count < _maxTries;
          if (again) open.add(index);
          results.add(
            '$label: not valid, '
            '${again ? 'will be repeated at the end' : 'given up'}',
          );
        }
        await _openRuns.writeAsString(jsonEncode(open), flush: true);
        if (!valid) {
          _show('Finishing the failed upload, not measured');
          await _sendUntilStored(prepared);
        }
      }
      await _emptyComputer();
      _show('Finished. The phone log is on the computer.');
    } on Object catch (e) {
      _show('Stopped: $e');
    } finally {
      running = false;
      _notify();
    }
  }

  /// The files of every run. See [Experiment.photosOnly].
  List<TransferItem> _choose(List<TransferItem> items) {
    if (!experiment.photosOnly) return items;
    final seen = <String>{};
    final chosen = [
      for (final item in items)
        if (seen.add(item.sha256)) item,
    ];
    if (chosen.length.isOdd) chosen.removeLast();
    if (chosen.isEmpty) throw StateError('At least two photos are needed');
    return chosen;
  }

  Future<List<TransferItem>> _prepare(List<(String, File)> files) async {
    final items = <TransferItem>[];
    for (final (name, file) in files) {
      _show('Reading file ${items.length + 1} of ${files.length}');
      items.add(await prepareItem(file, name));
    }
    return items;
  }

  /// The columns are those of experiments/m2_run_sheet.csv.
  Future<void> _saveTime(int index, ExperimentRun run, String seconds) async {
    if (!await _times.exists()) {
      await _times.writeAsString('round,condition,stopwatch_s,notes\n');
    }
    final condition = switch (run.stored) {
      Stored.nothing => 'first',
      Stored.half => 'half',
      Stored.everything => 'repeat',
    };
    await _times.writeAsString(
      '${index ~/ 3 + 1},$condition,$seconds,\n',
      mode: FileMode.append,
      flush: true,
    );
  }

  /// One run, exactly as the send screen does it. Returns whether every file
  /// arrived the way this experiment needs it.
  Future<bool> _measure(List<TransferItem> prepared, ExperimentRun run) async {
    final settings = run.settings;
    final items = experiment.timed
        ? await _prepare([for (final item in prepared) (item.name, item.file)])
        : [for (final item in prepared) _withNewId(item)];
    final api = UploadApi(connection);
    final manifest = ManifestClient(connection);
    final log = ClientLog(_log);
    final controller = SyncController(
      fetchManifest: () => manifest
          .fetch(items.first.requestId)
          .timeout(const Duration(seconds: 15)),
      uploader: LoggingUploader(
        RoutingUploader(
          settings: settings,
          whole: WholeUploader(api, retry: retry),
          chunked: ChunkedUploader(
            api,
            chunkSize: settings.chunkSize,
            retry: retry,
          ),
        ),
        log: log,
        settings: settings,
        parallel: settings.parallel,
      ),
    );
    var good = 0, skipped = 0;
    final skippedRows = <Future<void>>[];
    try {
      await controller.run(
        items,
        parallel: settings.parallel,
        onOutcome: (item, outcome) {
          if (controller.phase == SyncPhase.checking) {
            skippedRows.add(
              log.addSkipped(
                item,
                settings: settings,
                parallel: settings.parallel,
              ),
            );
          }
          if (outcome.result == TransferResult.duplicate) skipped++;
          if (outcome.result == TransferResult.ok &&
              (experiment.expectCut
                  ? outcome.retries > 0
                  : outcome.retries == 0 && outcome.bytesSent == item.size)) {
            good++;
          }
        },
      );
      await Future.wait(skippedRows);
    } finally {
      controller.dispose();
      api.close();
      manifest.close();
    }
    return skipped == run.skipped(items.length) &&
        good + skipped == items.length;
  }

  /// Sends [items] without writing to the phone log, and does not give up.
  Future<void> _sendUntilStored(List<TransferItem> items) async {
    for (final item in items) {
      while (true) {
        final api = UploadApi(connection);
        final TransferOutcome outcome;
        try {
          outcome = await ChunkedUploader(
            api,
            chunkSize: 4 << 20,
            retry: retry,
          ).upload(_withNewId(item));
        } finally {
          api.close();
        }
        if (outcome.result == TransferResult.ok ||
            outcome.result == TransferResult.duplicate) {
          break;
        }
        _checkAlive();
        _show('Trying again to send ${item.name}. ${outcome.message ?? ''}');
        await Future<void>.delayed(poll);
      }
    }
  }

  /// Asks the computer to delete the photos and waits until it stores nothing.
  Future<void> _emptyComputer() async {
    if (await _times.exists()) await _sendFile(_times, p.basename(_times.path));
    await _askComputer(logName, 0);
  }

  /// Asks the computer to delete half of the [count] files it stores.
  Future<void> _halveComputer(int count) =>
      _askComputer('${experiment.id}_phone_log.half.csv', count ~/ 2);

  /// Sends the phone log as [name], which is the request, and waits until the
  /// computer has moved it away and stores [left] files.
  Future<void> _askComputer(String name, int left) async {
    if (!await _log.exists()) {
      await _log.writeAsString('${ClientLog.header}\n');
    }
    _show('Waiting for the computer to delete photos');
    await _sendFile(_log, name);
    final waited = Stopwatch()..start();
    while (true) {
      final manifest = ManifestClient(connection);
      try {
        final stored = await manifest
            .fetch(newRequestId())
            .timeout(const Duration(seconds: 15));
        if (stored.length == left) return;
        if (waited.elapsed > const Duration(seconds: 20)) {
          _show('Still waiting. Is clear_between_runs.ps1 running?');
        }
      } on Exception catch (e) {
        _show('Waiting for the computer. ${describeError(e)}');
      } finally {
        manifest.close();
      }
      _checkAlive();
      await Future<void>.delayed(poll);
    }
  }

  /// Sends a small file of the runner itself, and does not give up.
  Future<void> _sendFile(File file, String name) async {
    while (true) {
      final api = UploadApi(connection);
      try {
        final result = await api.sendWhole(await prepareItem(file, name));
        if (result != TransferResult.hashMismatch) return;
      } on Exception catch (e) {
        _show('Waiting for the computer. ${describeError(e)}');
      } finally {
        api.close();
      }
      _checkAlive();
      await Future<void>.delayed(poll);
    }
  }

  TransferItem _withNewId(TransferItem item) => TransferItem(
    file: item.file,
    name: item.name,
    size: item.size,
    sha256: item.sha256,
    requestId: newRequestId(),
  );

  void _checkAlive() {
    if (_disposed) throw StateError('The screen was closed');
  }

  void _show(String text) {
    status = text;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
