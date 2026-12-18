import 'package:flutter/material.dart';

import 'transfer/sync_controller.dart';

/// Shows how far a sync is. It only reads the controller.
class SyncProgressView extends StatelessWidget {
  const SyncProgressView({super.key, required this.controller});

  final SyncController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final c = controller;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              switch (c.phase) {
                SyncPhase.idle => 'Ready to send',
                SyncPhase.checking => 'Checking what is already stored…',
                SyncPhase.sending => 'Sending ${c.finished} of ${c.total}',
                SyncPhase.done => 'Finished',
                SyncPhase.error => 'Could not sync: ${c.error}',
              },
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            LinearProgressIndicator(
              value: c.phase == SyncPhase.checking
                  ? null // an endless animation: the duration is unknown
                  : c.total == 0
                      ? 0
                      : c.finished / c.total,
            ),
            const SizedBox(height: 12),
            Text('${c.sent} sent · ${c.skipped} skipped · ${c.failed} failed'),
          ],
        );
      },
    );
  }
}
