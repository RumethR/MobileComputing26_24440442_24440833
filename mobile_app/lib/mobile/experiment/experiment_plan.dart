import '../transfer/transfer_settings.dart';

const _kb256 = 256 << 10;
const _mb1 = 1 << 20;
const _mb4 = 4 << 20;

TransferSettings _chunked(int chunkSize, int parallel) => TransferSettings(
    mode: UploadMode.chunked, chunkSize: chunkSize, parallel: parallel);

/// The M1 runs in the order of experiments/m1_auto_run_sheet.csv. A test checks
/// that the two are the same.
///
/// The first [m1FirstBatch] runs are the corners of the grid and its middle,
/// three times each. The rest brings all nine settings to five runs. Inside a
/// block no setting comes twice, so Wi-Fi that gets slowly better or worse
/// affects them about equally.
const m1FirstBatch = 15;

final m1Plan = <TransferSettings>[
  _chunked(_mb4, 4),
  _chunked(_kb256, 1),
  _chunked(_mb4, 1),
  _chunked(_kb256, 4),
  _chunked(_mb1, 2),

  _chunked(_kb256, 4),
  _chunked(_mb1, 2),
  _chunked(_mb4, 1),
  _chunked(_mb4, 4),
  _chunked(_kb256, 1),

  _chunked(_mb1, 2),
  _chunked(_mb4, 1),
  _chunked(_kb256, 1),
  _chunked(_kb256, 4),
  _chunked(_mb4, 4),

  // Second batch
  _chunked(_mb1, 4),
  _chunked(_mb4, 4),
  _chunked(_mb1, 1),
  _chunked(_kb256, 2),
  _chunked(_mb4, 2),
  _chunked(_kb256, 1),

  _chunked(_mb4, 2),
  _chunked(_mb1, 1),
  _chunked(_kb256, 4),
  _chunked(_kb256, 2),
  _chunked(_mb4, 1),
  _chunked(_mb1, 4),

  _chunked(_mb1, 1),
  _chunked(_mb1, 2),
  _chunked(_mb4, 4),
  _chunked(_kb256, 2),
  _chunked(_mb4, 2),
  _chunked(_mb1, 4),

  _chunked(_mb1, 1),
  _chunked(_mb1, 4),
  _chunked(_mb4, 2),
  _chunked(_kb256, 2),
  _chunked(_kb256, 1),
  _chunked(_mb4, 1),

  _chunked(_kb256, 2),
  _chunked(_mb1, 4),
  _chunked(_mb1, 2),
  _chunked(_kb256, 4),
  _chunked(_mb1, 1),
  _chunked(_mb4, 2),
];
