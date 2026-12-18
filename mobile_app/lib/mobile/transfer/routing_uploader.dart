import 'transfer_settings.dart';
import 'transfer_types.dart';

/// Picks the whole-file or the chunked uploader for each file, following the
/// Transfer settings. Callers only see a [FileUploader].
class RoutingUploader implements FileUploader {
  const RoutingUploader({
    required this.settings,
    required this.whole,
    required this.chunked,
  });

  final TransferSettings settings;
  final FileUploader whole;
  final FileUploader chunked;

  @override
  Future<TransferOutcome> upload(TransferItem item,
          {ProgressCallback? onProgress}) =>
      (settings.shouldChunk(item.size) ? chunked : whole)
          .upload(item, onProgress: onProgress);
}
