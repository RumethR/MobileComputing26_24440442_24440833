import 'dart:io';

/// Where the edge node is, as typed on the connect screen.
class EdgeConnection {
  const EdgeConnection({required this.baseUri, this.pairingToken});

  final Uri baseUri;
  final String? pairingToken;
}

/// One file that is ready to send: its hash is already known.
class TransferItem {
  const TransferItem({
    required this.file,
    required this.name,
    required this.size,
    required this.sha256,
    required this.requestId,
  });

  final File file;
  final String name;
  final int size;
  final String sha256;

  /// One ID per file, sent as X-Request-Id with every request for that file.
  /// A chunked upload makes many requests but is one row in each log, and the
  /// two logs are merged by this ID.
  final String requestId;
}

/// The `result` column of client_log.csv (docs/api.md, Phone metrics log).
enum TransferResult { ok, duplicate, hashMismatch, failed }

/// What happened to one file. This is what the phone log is written from.
class TransferOutcome {
  const TransferOutcome(this.result, {this.bytesSent = 0, this.message});

  final TransferResult result;

  /// Bytes put on the wire for this file, counting anything sent twice.
  final int bytesSent;

  /// Why it failed, for the user and for debugging.
  final String? message;
}

/// Called as bytes are confirmed, so the UI can draw a progress bar.
typedef ProgressCallback = void Function(int confirmedBytes, int totalBytes);

/// Sends one file. The whole-file uploader and the chunked uploader both
/// implement this, so the code that schedules files does not care which is used.
///
/// Implementations report problems in the outcome and do not throw.
abstract interface class FileUploader {
  Future<TransferOutcome> upload(TransferItem item,
      {ProgressCallback? onProgress});
}
