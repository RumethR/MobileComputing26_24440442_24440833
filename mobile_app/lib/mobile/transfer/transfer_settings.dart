import 'package:shared_preferences/shared_preferences.dart';

/// The names are also the values of the `mode` column in client_log.csv.
enum UploadMode { auto, whole, chunked }

/// The experiment variables that can be changed on the phone.
class TransferSettings {
  const TransferSettings({
    this.mode = UploadMode.auto,
    this.chunkSize = 1 << 20,
    this.parallel = 1,
  });

  static const chunkSizes = [256 << 10, 1 << 20, 4 << 20];
  static const parallelOptions = [1, 2, 4];

  /// In Auto, files of this size and above are sent in chunks.
  static const autoThreshold = 8 << 20;

  final UploadMode mode;
  final int chunkSize;
  final int parallel;

  bool shouldChunk(int fileSize) => switch (mode) {
        UploadMode.auto => fileSize >= autoThreshold,
        UploadMode.whole => false,
        UploadMode.chunked => true,
      };

  TransferSettings copyWith({UploadMode? mode, int? chunkSize, int? parallel}) =>
      TransferSettings(
        mode: mode ?? this.mode,
        chunkSize: chunkSize ?? this.chunkSize,
        parallel: parallel ?? this.parallel,
      );

  static const _modeKey = 'transfer_mode';
  static const _chunkKey = 'transfer_chunk_size';
  static const _parallelKey = 'transfer_parallel';

  /// Values that are no longer offered fall back to the default.
  static Future<TransferSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    const fallback = TransferSettings();
    final chunk = prefs.getInt(_chunkKey);
    final parallel = prefs.getInt(_parallelKey);
    return TransferSettings(
      mode: UploadMode.values.asNameMap()[prefs.getString(_modeKey)] ??
          fallback.mode,
      chunkSize: chunkSizes.contains(chunk) ? chunk! : fallback.chunkSize,
      parallel:
          parallelOptions.contains(parallel) ? parallel! : fallback.parallel,
    );
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_modeKey, mode.name);
    await prefs.setInt(_chunkKey, chunkSize);
    await prefs.setInt(_parallelKey, parallel);
  }
}
