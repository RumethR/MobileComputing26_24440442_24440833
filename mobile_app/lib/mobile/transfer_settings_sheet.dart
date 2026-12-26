import 'package:flutter/material.dart';

import 'transfer/transfer_settings.dart';

/// Opens the sheet. Every change is saved at once, so closing the sheet in any
/// way keeps it.
Future<void> showTransferSettings(BuildContext context) async {
  final settings = await TransferSettings.load();
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => TransferSettingsSheet(initial: settings),
  );
}

class TransferSettingsSheet extends StatefulWidget {
  const TransferSettingsSheet({super.key, required this.initial});

  final TransferSettings initial;

  @override
  State<TransferSettingsSheet> createState() => _TransferSettingsSheetState();
}

class _TransferSettingsSheetState extends State<TransferSettingsSheet> {
  late TransferSettings _settings = widget.initial;

  void _update(TransferSettings next) {
    setState(() => _settings = next);
    next.save();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Transfer settings',
                style: Theme.of(context).textTheme.titleLarge),
            _choice(
              label: 'Upload mode',
              options: const {
                UploadMode.auto: 'Auto',
                UploadMode.whole: 'Whole',
                UploadMode.chunked: 'Chunked',
              },
              value: _settings.mode,
              onChanged: (v) => _update(_settings.copyWith(mode: v)),
            ),
            _choice(
              label: 'Chunk size',
              options: {
                for (final s in TransferSettings.chunkSizes)
                  s: s < 1 << 20 ? '${s >> 10} KB' : '${s >> 20} MB',
              },
              value: _settings.chunkSize,
              onChanged: (v) => _update(_settings.copyWith(chunkSize: v)),
            ),
            _choice(
              label: 'Files at the same time',
              options: {
                for (final n in TransferSettings.parallelOptions) n: '$n',
              },
              value: _settings.parallel,
              onChanged: (v) => _update(_settings.copyWith(parallel: v)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _choice<T extends Object>({
    required String label,
    required Map<T, String> options,
    required T value,
    required ValueChanged<T> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label),
          const SizedBox(height: 8),
          SegmentedButton<T>(
            showSelectedIcon: false,
            segments: [
              for (final MapEntry(:key, :value) in options.entries)
                ButtonSegment(value: key, label: Text(value)),
            ],
            selected: {value},
            onSelectionChanged: (s) => onChanged(s.single),
          ),
        ],
      ),
    );
  }
}
