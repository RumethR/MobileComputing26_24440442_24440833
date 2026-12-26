import 'transfer_types.dart';

/// Counts what happens while one file is sent. It is separate from the return
/// value, so the numbers survive when sending fails halfway.
class SendTally {
  /// Bytes handed to the network, counting anything sent twice. The operating
  /// system may still hold some of them when a connection is cut, so after a
  /// cut this can be a little higher than what the edge node received.
  int bytesSent = 0;
  int retries = 0;
  DateTime? cutUtc;
  DateTime? resumedUtc;

  void sent(int bytes) {
    if (cutUtc != null) resumedUtc ??= DateTime.now().toUtc();
    bytesSent += bytes;
  }

  void connectionLost() {
    cutUtc ??= DateTime.now().toUtc();
    retries++;
  }

  TransferOutcome outcome(TransferResult result, {String? message}) =>
      TransferOutcome(
        result,
        bytesSent: bytesSent,
        message: message,
        retries: retries,
        cutUtc: cutUtc,
        resumedUtc: resumedUtc,
      );
}
