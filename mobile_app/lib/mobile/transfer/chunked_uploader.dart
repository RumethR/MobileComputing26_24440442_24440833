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

  // TODO: RUMETH - send the file, chunk by chunk, until the edge node has it.
  //
  // WHY IT MATTERS
  // This loop is what experiment M1 measures. Every pass costs one request and
  // one wait for the answer, whatever the chunk size. With 256 KB chunks a
  // 246 MB video pays that cost about 940 times, with 4 MB chunks about 59
  // times. But a lost connection wastes at most the chunk in flight, so bigger
  // chunks cost more to recover (M3). Memory use is roughly chunk size times
  // the number of files sent at once.
  //
  // WHAT TO BUILD
  // Begin at [offset]. While the edge node does not have all [item.size] bytes:
  // read a chunk, send it with api.putChunk, add it to the tally, report
  // progress, and continue where the edge node says.
  //
  // DECIDE
  //   1. Who owns the position: your own counter, or the nextOffset in the
  //      answer? What happens under each choice if an answer gets lost?
  //   2. What a 409 (accepted == false) means for the next pass, and whether
  //      the chunk you just sent still counts in tally.bytesSent. Look at how
  //      M3 uses that number in docs/api.md.
  //   3. When to give up. An edge node that keeps returning the same
  //      nextOffset must not keep the phone in this loop forever. Throw an
  //      Exception, and upload() turns it into a failed outcome.
  //
  // TOOLS
  //   await _readChunk(file, at, item.size)   the next chunk, shorter at the end
  //   onProgress?.call(confirmed, item.size)  confirmed = bytes it really has
  //
  // CHECK
  //   flutter test test/mobile/chunked_uploader_test.dart
  Future<void> _sendChunks(
    RandomAccessFile file,
    TransferItem item,
    String uploadId,
    int offset,
    SendTally tally,
    ProgressCallback? onProgress,
  ) async {
    throw UnimplementedError('TODO: RUMETH - the chunk loop');
  }

  /// Reads one chunk starting at [offset]. Only this chunk is in memory, so a
  /// large video never has to fit in the phone's RAM.
  // ignore: unused_element
  Future<Uint8List> _readChunk(
      RandomAccessFile file, int offset, int size) async {
    final remaining = size - offset;
    await file.setPosition(offset);
    return file.read(remaining < chunkSize ? remaining : chunkSize);
  }
}
