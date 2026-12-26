import 'transfer_types.dart';

/// Called when one file is done, in the order files finish.
typedef OutcomeCallback = void Function(
    TransferItem item, TransferOutcome outcome);

/// Sends [items] with at most [parallel] uploads running at once, and returns
/// the outcomes in the same order as [items].
//
// TODO: RUMETH - make `parallel` work.
//
// WHY IT MATTERS
// "Parallel connections" is the second variable in experiment M1, and this
// function is the only place that creates it. The version below sends one file
// at a time whatever the setting says. The experiment would show no difference
// between 1, 2 and 4, and the conclusion would be wrong.
//
// HOW DART DOES THIS
// Dart runs your code on one thread. That is enough here, because an upload
// spends nearly all its time waiting for the network or the disk. Calling an
// async function starts it. `await` waits for it, and lets others run in the
// meantime. So you control parallelism by choosing when to await. No threads
// or isolates are needed. (Hashing is different: it keeps the CPU busy, and can
// make the UI stutter.)
//
// DECIDE
//   1. Batches or workers?
//        Batches: start 4, wait for all 4, start the next 4. Easy, but when one
//        is a 246 MB video, three connections sit idle until it is done.
//        Workers: start 4 loops that each take the next file when they are
//        free. The number of connections stays at 4 until files run out.
//      Which of the two measures "4 parallel connections"?
//   2. How do workers share the list without sending a file twice? Remember
//      that nothing else runs between two awaits.
//   3. One failed file must not stop the others. Uploaders should report
//      failures as an outcome, but what if one throws anyway?
//
// TOOLS
//   Future.wait([...])   waits for several futures that are already running
//
// CHECK
//   flutter test test/mobile/transfer_queue_test.dart
Future<List<TransferOutcome>> runTransfers(
  List<TransferItem> items,
  FileUploader uploader, {
  required int parallel,
  OutcomeCallback? onOutcome,
}) async {
  final outcomes = <TransferOutcome>[];
  for (final item in items) {
    final outcome = await uploader.upload(item);
    outcomes.add(outcome);
    onOutcome?.call(item, outcome);
  }
  return outcomes;
}
