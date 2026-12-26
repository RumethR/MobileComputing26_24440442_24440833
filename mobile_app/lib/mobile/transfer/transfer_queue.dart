import 'transfer_types.dart';

/// Called when one file is done, in the order files finish.
typedef OutcomeCallback = void Function(
    TransferItem item, TransferOutcome outcome);

/// Sends [items] with at most [parallel] uploads running at once, and returns
/// the outcomes in the same order as [items].
///
/// It starts [parallel] workers, and each takes the next file when it is free.
/// Sending in batches would leave connections idle until the slowest file of a
/// batch, often a video, is done. "4 parallel connections" in experiment M1
/// would then often mean fewer than 4.
Future<List<TransferOutcome>> runTransfers(
  List<TransferItem> items,
  FileUploader uploader, {
  required int parallel,
  OutcomeCallback? onOutcome,
}) async {
  if (parallel < 1) {
    throw ArgumentError.value(parallel, 'parallel', 'must be at least 1');
  }
  final outcomes = List<TransferOutcome?>.filled(items.length, null);
  var next = 0;

  Future<void> worker() async {
    while (next < items.length) {
      // No await between the check and the increment, so no other worker can
      // run in between and take the same file.
      final index = next++;
      final item = items[index];
      TransferOutcome outcome;
      try {
        outcome = await uploader.upload(item);
      } catch (e) {
        // Uploaders should not throw. If one does, it costs only this file.
        outcome = TransferOutcome(TransferResult.failed, message: '$e');
      }
      outcomes[index] = outcome;
      onOutcome?.call(item, outcome);
    }
  }

  await Future.wait([for (var i = 0; i < parallel; i++) worker()]);
  return [for (final outcome in outcomes) outcome!];
}
