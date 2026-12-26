import 'dart:io';

import 'transfer_settings.dart';
import 'transfer_types.dart';

/// Writes client_log.csv, one row per file (docs/api.md, Phone metrics log).
class ClientLog {
  ClientLog(this.file);

  final File file;
  Future<void> _queue = Future.value(); // one row at a time

  static const header = 'request_id,filename,bytes,mode,chunk_size,parallel,'
      'started_utc,ended_utc,result,bytes_sent,retries,cut_utc,resumed_utc';

  Future<void> add(TransferItem item, TransferOutcome outcome,
      {required TransferSettings settings,
      required int parallel,
      required DateTime startedUtc,
      required DateTime endedUtc}) {
    final row = [
      item.requestId,
      _csv(item.name),
      item.size,
      settings.mode.name,
      settings.shouldChunk(item.size) ? settings.chunkSize : '',
      parallel,
      startedUtc.toIso8601String(),
      endedUtc.toIso8601String(),
      switch (outcome.result) {
        TransferResult.ok => 'ok',
        TransferResult.duplicate => 'duplicate',
        TransferResult.hashMismatch => 'hash_mismatch',
        TransferResult.failed => 'failed',
      },
      outcome.bytesSent,
      outcome.retries,
      outcome.cutUtc?.toIso8601String() ?? '',
      outcome.resumedUtc?.toIso8601String() ?? '',
    ].join(',');

    final write = _queue.then((_) async {
      if (!await file.exists()) await file.writeAsString('$header\n');
      await file.writeAsString('$row\n', mode: FileMode.append, flush: true);
    });
    _queue = write.catchError((_) {}); // one failure must not block the rest
    return write;
  }

  /// The row of a file the edge node already had. It never reaches an uploader,
  /// so [LoggingUploader] cannot write it.
  Future<void> addSkipped(TransferItem item,
      {required TransferSettings settings, required int parallel}) {
    final now = DateTime.now().toUtc();
    return add(item, const TransferOutcome(TransferResult.duplicate),
        settings: settings,
        parallel: parallel,
        startedUtc: now,
        endedUtc: now);
  }

  static String _csv(String s) => s.contains(RegExp('[,"\n]'))
      ? '"${s.replaceAll('"', '""')}"'
      : s;
}

/// Times each upload and writes its row to the log.
class LoggingUploader implements FileUploader {
  LoggingUploader(this.inner,
      {required this.log, required this.settings, required this.parallel});

  final FileUploader inner;
  final ClientLog log;
  final TransferSettings settings;
  final int parallel;

  @override
  Future<TransferOutcome> upload(TransferItem item,
      {ProgressCallback? onProgress}) async {
    final started = DateTime.now().toUtc();
    final outcome = await inner.upload(item, onProgress: onProgress);
    await log.add(item, outcome,
        settings: settings,
        parallel: parallel,
        startedUtc: started,
        endedUtc: DateTime.now().toUtc());
    return outcome;
  }
}
