import 'transfer_types.dart';

/// Which files to send and which to skip.
class SyncPlan {
  const SyncPlan({required this.toSend, required this.skipped});

  final List<TransferItem> toSend;
  final List<TransferItem> skipped;
}

/// Skips files the edge node has, and repeats within the selection itself.
/// Files are compared by content hash, so a renamed copy is still a duplicate
/// and two different photos called IMG_0001.JPG are not.
SyncPlan planSync(List<TransferItem> items, Set<String> storedHashes) {
  final known = {...storedHashes};
  final toSend = <TransferItem>[];
  final skipped = <TransferItem>[];
  for (final item in items) {
    // Set.add returns false when the value was already there.
    (known.add(item.sha256) ? toSend : skipped).add(item);
  }
  return SyncPlan(toSend: toSend, skipped: skipped);
}
