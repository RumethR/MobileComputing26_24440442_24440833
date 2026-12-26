import 'dart:io';

import 'send_tally.dart';

/// The edge node answers, but the upload gets no further. Trying again would
/// only repeat that, so [RetryPolicy] does not.
class UploadStuckException implements Exception {
  UploadStuckException(this.offset);

  final int offset;

  @override
  String toString() => 'The computer is stuck at byte $offset of this file';
}

/// How long to wait before each new try after a lost connection.
class RetryPolicy {
  const RetryPolicy({
    this.delays = const [
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 4),
      Duration(seconds: 5),
    ],
    this.maxFailures = 20,
  });

  /// The last delay is used for every later try. It is kept short, because the
  /// wait is part of the recovery time that M3 measures.
  final List<Duration> delays;

  /// Give up after this many failures in a row without sending anything.
  final int maxFailures;

  /// Runs [attempt] until it succeeds. Only a lost connection ([IOException])
  /// is tried again. An error answer such as "wrong code" would only repeat.
  Future<T> run<T>(SendTally tally, Future<T> Function() attempt) async {
    var failures = 0;
    while (true) {
      final before = tally.bytesSent;
      try {
        return await attempt();
      } on IOException {
        if (tally.bytesSent > before) failures = 0; // it did get further
        if (failures >= maxFailures) rethrow;
        tally.connectionLost();
        await Future<void>.delayed(
            delays[failures < delays.length ? failures : delays.length - 1]);
        failures++;
      }
    }
  }
}
