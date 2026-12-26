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
import '../transfer/transfer_settings.dart';
import '../transfer/transfer_types.dart';
import '../transfer/upload_api.dart';
import '../transfer/whole_uploader.dart';

/// Sends the same files once per entry of [plan], without anybody tapping.
///
/// Every run goes through the same upload code as the send screen. Between two
/// runs the computer has to be emptied. For that the phone sends its own log
/// file as [logName]. experiments/scripts/clear_between_runs.ps1 waits for this
/// file, deletes the received photos and moves the log away. The next run
/// starts only when the computer says that it stores nothing.
class ExperimentRunner extends ChangeNotifier {
  ExperimentRunner({
    required this.connection,
    required this.files,
    required this.plan,
    required this.directory,
    this.logName = 'm1_phone_log.csv',
    this.pause = const Duration(seconds: 5),
    this.poll = const Duration(seconds: 1),
    this.retry = const RetryPolicy(),
  });

  final EdgeConnection connection;

  /// Name and file of everything that is sent in each run.
  final List<(String, File)> files;
  final List<TransferSettings> plan;

  /// Where the phone log and the list of open runs are kept.
  final Directory directory;
  final String logName;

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
  File get _openRuns => File('${_log.path}.open.json');

  /// Positions in [plan] that still have to be done. A failed run is added
  /// again at the end. Kept on disk, so a stopped app can go on later.
  Future<List<int>> openRuns() async {
    if (!await _openRuns.exists()) {
      return [for (var i = 0; i < plan.length; i++) i];
    }
    final saved = (jsonDecode(await _openRuns.readAsString()) as List).cast<int>();
    return [
      for (final i in saved)
        if (i < plan.length) i,
    ];
  }

  /// Forgets the progress. The old log is renamed, not deleted.
  Future<void> startOver() async {
    if (await _openRuns.exists()) await _openRuns.delete();
    if (await _log.exists()) {
      final stamp = DateTime.now().millisecondsSinceEpoch;
      await _log.rename(p.join(directory.path, 'old_${stamp}_$logName'));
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
      final prepared = <TransferItem>[];
      for (final (name, file) in files) {
        _show('Reading file ${prepared.length + 1} of ${files.length}');
        prepared.add(await prepareItem(file, name));
      }

      // Not measured. It also finishes any upload that an earlier attempt left
      // half done, because a measured run would continue it and look faster.
      await _emptyComputer();
      _show('Warm-up, not measured');
      await _sendUntilStored(prepared);
      await _emptyComputer();

      bool wanted(int index) => first == null || index < first;
      while (open.any(wanted)) {
        final index = open.removeAt(open.indexWhere(wanted));
        final settings = plan[index];
        final label = 'Run ${index + 1}: ${describe(settings)}';
        await Future<void>.delayed(pause);
        _show('$label (${open.where(wanted).length} left after this)');
        final watch = Stopwatch()..start();
        final failed = await _measure(prepared, settings);
        final seconds = (watch.elapsedMilliseconds / 1000).toStringAsFixed(1);

        if (failed.isEmpty) {
          results.add('$label: valid, $seconds s');
        } else {
          final count = tries[index] = (tries[index] ?? 0) + 1;
          final again = count < _maxTries;
          if (again) open.add(index);
          results.add('$label: not valid, '
              '${again ? 'will be repeated at the end' : 'given up'}');
        }
        await _openRuns.writeAsString(jsonEncode(open), flush: true);
        if (failed.isNotEmpty) {
          _show('Finishing the failed upload, not measured');
          await _sendUntilStored(failed);
        }
        await _emptyComputer();
      }
      _show('Finished. The phone log is on the computer.');
    } on Object catch (e) {
      _show('Stopped: $e');
    } finally {
      running = false;
      _notify();
    }
  }

  static String describe(TransferSettings s) {
    final size = s.chunkSize < 1 << 20
        ? '${s.chunkSize >> 10} KB'
        : '${s.chunkSize >> 20} MB';
    return '${s.mode.name}, $size, ${s.parallel} at the same time';
  }

  /// One run, exactly as the send screen does it. Returns the files that did
  /// not arrive in one go.
  Future<List<TransferItem>> _measure(
      List<TransferItem> prepared, TransferSettings settings) async {
    final items = [for (final item in prepared) _withNewId(item)];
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
          chunked: ChunkedUploader(api,
              chunkSize: settings.chunkSize, retry: retry),
        ),
        log: log,
        settings: settings,
        parallel: settings.parallel,
      ),
    );
    final good = <TransferItem>{};
    final skippedRows = <Future<void>>[];
    try {
      await controller.run(items, parallel: settings.parallel,
          onOutcome: (item, outcome) {
        if (controller.phase == SyncPhase.checking) {
          skippedRows.add(log.addSkipped(item,
              settings: settings, parallel: settings.parallel));
        }
        if (outcome.result == TransferResult.ok &&
            outcome.retries == 0 &&
            outcome.bytesSent == item.size) {
          good.add(item);
        }
      });
      await Future.wait(skippedRows);
    } finally {
      controller.dispose();
      api.close();
      manifest.close();
    }
    return [
      for (final item in items)
        if (!good.contains(item)) item,
    ];
  }

  /// Sends [items] without writing to the phone log, and does not give up.
  Future<void> _sendUntilStored(List<TransferItem> items) async {
    for (final item in items) {
      while (true) {
        final api = UploadApi(connection);
        final TransferOutcome outcome;
        try {
          outcome = await ChunkedUploader(api, chunkSize: 4 << 20, retry: retry)
              .upload(_withNewId(item));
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

  /// Sends the phone log, which asks the computer to delete the photos, and
  /// waits until it stores nothing.
  Future<void> _emptyComputer() async {
    if (!await _log.exists()) {
      await _log.writeAsString('${ClientLog.header}\n');
    }
    _show('Waiting for the computer to delete the photos');
    final waited = Stopwatch()..start();
    var asked = false;
    while (true) {
      final api = UploadApi(connection);
      final manifest = ManifestClient(connection);
      try {
        if (!asked) {
          final result = await api.sendWhole(await prepareItem(_log, logName));
          asked = result == TransferResult.ok ||
              result == TransferResult.duplicate;
        } else {
          final stored = await manifest
              .fetch(newRequestId())
              .timeout(const Duration(seconds: 15));
          if (stored.isEmpty) return;
        }
        if (waited.elapsed > const Duration(seconds: 20)) {
          _show('Still waiting. Is clear_between_runs.ps1 running?');
        }
      } on Exception catch (e) {
        _show('Waiting for the computer. ${describeError(e)}');
      } finally {
        api.close();
        manifest.close();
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
      requestId: newRequestId());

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
