import 'retry.dart';
import 'send_tally.dart';
import 'transfer_types.dart';
import 'upload_api.dart';

/// Sends one file in a single request. After a lost connection it starts again
/// from the first byte, which is what M3 compares resuming with.
class WholeUploader implements FileUploader {
  WholeUploader(this.api, {this.retry = const RetryPolicy()});

  final UploadApi api;
  final RetryPolicy retry;

  @override
  Future<TransferOutcome> upload(TransferItem item,
      {ProgressCallback? onProgress}) async {
    final tally = SendTally();
    try {
      final result = await retry.run(tally, () {
        var sent = 0;
        return api.sendWhole(item, onSent: (bytes) {
          tally.sent(bytes);
          sent += bytes;
          onProgress?.call(sent, item.size);
        });
      });
      return tally.outcome(result);
    } on Exception catch (e) {
      return tally.outcome(TransferResult.failed, message: describeError(e));
    }
  }
}
