import 'package:flutter/foundation.dart';

import 'sync_planner.dart';
import 'transfer_queue.dart';
import 'transfer_types.dart';

enum SyncPhase { idle, checking, sending, done, error }

/// Runs one sync and holds its state. Widgets listen to it and redraw, so no
/// transfer code lives inside a widget and no widget is needed to test it.
class SyncController extends ChangeNotifier {
  SyncController({required this.fetchManifest, required this.uploader});

  /// Returns the hashes the edge node has (ManifestClient.fetch in the app).
  final Future<Set<String>> Function() fetchManifest;
  final FileUploader uploader;

  SyncPhase phase = SyncPhase.idle;
  int total = 0;
  int sent = 0;
  int skipped = 0;
  int failed = 0;
  String? error;

  int get finished => sent + skipped + failed;

  bool _disposed = false;

  /// [onOutcome] is also called for skipped files, so the phone log gets its
  /// one row per file.
  Future<void> run(List<TransferItem> items,
      {required int parallel, OutcomeCallback? onOutcome}) async {
    if (phase == SyncPhase.checking || phase == SyncPhase.sending) return;
    total = items.length;
    sent = skipped = failed = 0;
    error = null;
    _enter(SyncPhase.checking);

    try {
      final plan = planSync(items, await fetchManifest());
      for (final item in plan.skipped) {
        skipped++;
        onOutcome?.call(item, const TransferOutcome(TransferResult.duplicate));
      }
      _enter(SyncPhase.sending);

      await runTransfers(plan.toSend, uploader, parallel: parallel,
          onOutcome: (item, outcome) {
        switch (outcome.result) {
          case TransferResult.ok:
            sent++;
          case TransferResult.duplicate:
            skipped++;
          case TransferResult.hashMismatch || TransferResult.failed:
            failed++;
        }
        onOutcome?.call(item, outcome);
        _notify();
      });
      _enter(SyncPhase.done);
    } on Exception catch (e) {
      error = '$e';
      _enter(SyncPhase.error);
    }
  }

  void _enter(SyncPhase next) {
    phase = next;
    _notify();
  }

  /// The user may leave the screen while files are still being sent.
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
