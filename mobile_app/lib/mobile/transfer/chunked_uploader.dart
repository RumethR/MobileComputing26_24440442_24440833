import 'dart:io';
import 'dart:typed_data';

import '../../core/upload_models.dart';
import 'retry.dart';
import 'send_tally.dart';
import 'transfer_types.dart';
import 'upload_api.dart';

/// Sends one file in chunks: start, send every chunk in order, complete.
class ChunkedUploader implements FileUploader {
  ChunkedUploader(this.api,
      {required this.chunkSize, this.retry = const RetryPolicy()});

  final UploadApi api;
  final int chunkSize;
  final RetryPolicy retry;

  @override
  Future<TransferOutcome> upload(TransferItem item,
      {ProgressCallback? onProgress}) async {
    final tally = SendTally();
    RandomAccessFile? file;
    try {
      final source = file = await item.file.open();

      // The edge node returns an unfinished upload of the same file if it has
      // one. That is how sending continues after the app was restarted.
      final start = await retry.run(
          tally,
          () => api.start(
              StartUploadRequest(
                  filename: item.name,
                  fileSize: item.size,
                  sha256: item.sha256,
                  chunkSize: chunkSize),
              item.requestId));
      if (start.duplicate) return tally.outcome(TransferResult.duplicate);
      final uploadId = start.uploadId!;

      var firstTry = true;
      final verified = await retry.run(tally, () async {
        var offset = start.nextOffset;
        if (!firstTry) {
          // The connection was lost. Ask what arrived and go on from there.
          final status = await api.status(uploadId, item.requestId);
          offset = status.nextOffset;
          // Finished already: only the last answer was lost.
          if (status.state != UploadState.inProgress) {
            return status.state == UploadState.complete;
          }
        }
        firstTry = false;
        await _sendChunks(source, item, uploadId, offset, tally, onProgress);
        return api.complete(uploadId, item.requestId);
      });
      return tally
          .outcome(verified ? TransferResult.ok : TransferResult.hashMismatch);
    } on Exception catch (e) {
      return tally.outcome(TransferResult.failed, message: describeError(e));
    } finally {
      await file?.close();
    }
  }

  /// Sends chunks from [offset] until the edge node has all of [item].
  ///
  /// The edge node owns the position: every pass continues at the `nextOffset`
  /// it answered, and the phone keeps no count of its own. If an answer is lost
  /// or a chunk is refused (409), the two sides therefore cannot disagree. A
  /// 409 needs no special case, because it also says where to continue.
  Future<void> _sendChunks(
    RandomAccessFile file,
    TransferItem item,
    String uploadId,
    int offset,
    SendTally tally,
    ProgressCallback? onProgress,
  ) async {
    var at = offset;
    var furthest = offset;
    var stalls = 0;

    while (at < item.size) {
      final chunk = await _readChunk(file, at, item.size);
      if (chunk.isEmpty) {
        throw FileSystemException('File became shorter while sending', item.name);
      }

      // Counted while sending: a refused or cut chunk used the network too. The
      // phone cannot see how much of a cut chunk left the device, so after a
      // cut this is at most one chunk too high. The edge node's bytes_received
      // is exact.
      final reply = await api.putChunk(uploadId, at, chunk, item.requestId,
          onSent: tally.sent);
      final next = reply.nextOffset;
      if (next < 0 || next > item.size) {
        throw HttpException('Edge node asked for offset $next of ${item.size}');
      }

      // Going back is allowed, but only getting further than ever before
      // clears the count. So an edge node that stands still, or jumps back and
      // forth, cannot keep the phone here forever.
      if (next <= at && ++stalls >= _maxStalls) {
        throw UploadStuckException(next);
      }
      if (next > furthest) {
        furthest = next;
        stalls = 0;
        onProgress?.call(next, item.size);
      }
      at = next;
    }
  }

  /// Chunks in a row that may bring no progress before the upload fails.
  static const _maxStalls = 3;

  /// Reads one chunk starting at [offset]. Only this chunk is in memory, so a
  /// large video never has to fit in the phone's RAM.
  Future<Uint8List> _readChunk(
      RandomAccessFile file, int offset, int size) async {
    final remaining = size - offset;
    await file.setPosition(offset);
    return file.read(remaining < chunkSize ? remaining : chunkSize);
  }
}
