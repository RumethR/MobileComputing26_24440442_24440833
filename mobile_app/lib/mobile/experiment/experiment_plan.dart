import '../transfer/transfer_settings.dart';

/// What the computer has when a run starts.
enum Stored { nothing, half, everything }

class ExperimentRun {
  const ExperimentRun(this.settings, {this.stored = Stored.nothing});

  final TransferSettings settings;
  final Stored stored;

  /// How many of [files] files the phone should skip.
  int skipped(int files) => switch (stored) {
    Stored.nothing => 0,
    Stored.half => files ~/ 2,
    Stored.everything => files,
  };

  @override
  String toString() {
    final size = settings.chunkSize < _mb1
        ? '${settings.chunkSize >> 10} KB'
        : '${settings.chunkSize >> 20} MB';
    return [
      settings.mode.name,
      if (settings.mode != UploadMode.whole) size,
      '${settings.parallel} at the same time',
      if (stored != Stored.nothing) '${stored.name} stored',
    ].join(', ');
  }
}

class Experiment {
  Experiment({
    required this.id,
    required this.plan,
    int? firstBatch,
    this.expectCut = false,
    this.timed = false,
    this.mediaSet,
    this.photosOnly = false,
  }) : firstBatch = firstBatch ?? plan.length;

  /// The first argument of merge_logs.dart, and the start of the log's name.
  final String id;
  final List<ExperimentRun> plan;

  /// How many runs of the plan are done before the page stops and asks.
  final int firstBatch;

  /// cut_connection.ps1 cuts every upload once, so a run without it is wrong.
  final bool expectCut;

  /// Also writes how long each run took from start to end, hashing included.
  /// The phone log has no duration for skipped files.
  final bool timed;

  /// The files every run must send. Other picked files are left out, so the
  /// second batch cannot use a different set than the first.
  final Set<String>? mediaSet;

  /// Leaves out videos, second copies of a photo, and one photo if the number
  /// is odd, because half of them must be skipped.
  final bool photosOnly;

  static final _photo = RegExp(r'\.(jpe?g|png|heic)$', caseSensitive: false);

  bool wants(String filename) =>
      (mediaSet?.contains(filename) ?? true) &&
      (!photosOnly || _photo.hasMatch(filename));
}

const _kb256 = 256 << 10;
const _mb1 = 1 << 20;
const _mb4 = 4 << 20;

ExperimentRun _run(
  int chunkSize,
  int parallel, {
  UploadMode mode = UploadMode.chunked,
  Stored stored = Stored.nothing,
}) => ExperimentRun(
  TransferSettings(mode: mode, chunkSize: chunkSize, parallel: parallel),
  stored: stored,
);

/// The M1 runs in the order of experiments/m1_auto_run_sheet.csv. A test checks
/// that the two are the same.
///
/// The first [m1FirstBatch] runs are the corners of the grid and its middle,
/// three times each. The rest brings all nine settings to five runs. Inside a
/// block no setting comes twice, so Wi-Fi that gets slowly better or worse
/// affects them about equally.
const m1FirstBatch = 15;

final m1 = Experiment(
  id: 'm1',
  firstBatch: m1FirstBatch,
  mediaSet: const {
    'IMG_3476.mov',
    'IMG_3500.mov',
    'IMG_3592_edit.mov',
    'IMG_3599_edit.mov',
  },
  plan: [
    _run(_mb4, 4),
    _run(_kb256, 1),
    _run(_mb4, 1),
    _run(_kb256, 4),
    _run(_mb1, 2),

    _run(_kb256, 4),
    _run(_mb1, 2),
    _run(_mb4, 1),
    _run(_mb4, 4),
    _run(_kb256, 1),

    _run(_mb1, 2),
    _run(_mb4, 1),
    _run(_kb256, 1),
    _run(_kb256, 4),
    _run(_mb4, 4),

    // Second batch
    _run(_mb1, 4),
    _run(_mb4, 4),
    _run(_mb1, 1),
    _run(_kb256, 2),
    _run(_mb4, 2),
    _run(_kb256, 1),

    _run(_mb4, 2),
    _run(_mb1, 1),
    _run(_kb256, 4),
    _run(_kb256, 2),
    _run(_mb4, 1),
    _run(_mb1, 4),

    _run(_mb1, 1),
    _run(_mb1, 2),
    _run(_mb4, 4),
    _run(_kb256, 2),
    _run(_mb4, 2),
    _run(_mb1, 4),

    _run(_mb1, 1),
    _run(_mb1, 4),
    _run(_mb4, 2),
    _run(_kb256, 2),
    _run(_kb256, 1),
    _run(_mb4, 1),

    _run(_kb256, 2),
    _run(_mb1, 4),
    _run(_mb1, 2),
    _run(_kb256, 4),
    _run(_mb1, 1),
    _run(_mb4, 2),
  ],
);

/// One large video, sent in chunks and whole in turn.
final m3 = Experiment(
  id: 'm3',
  expectCut: true,
  plan: [
    for (var i = 0; i < 5; i++) ...[
      _run(_mb1, 1),
      _run(_mb1, 1, mode: UploadMode.whole),
    ],
  ],
);

/// Five rounds: nothing stored, then everything, then half.
final m2 = Experiment(
  id: 'm2',
  timed: true,
  photosOnly: true,
  plan: [
    for (var i = 0; i < 5; i++) ...[
      _run(_mb1, 1),
      _run(_mb1, 1, stored: Stored.everything),
      _run(_mb1, 1, stored: Stored.half),
    ],
  ],
);
