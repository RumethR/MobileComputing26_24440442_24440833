/// Body of `POST /v1/uploads`: what the phone promises to send.
class StartUploadRequest {
  const StartUploadRequest({
    required this.filename,
    required this.size,
    required this.sha256,
    required this.chunkSize,
  });

  final String filename;
  final int size;
  final String sha256;
  final int chunkSize;

  /// Throws [FormatException] if a field is missing or has the wrong type, so
  /// the server can answer 400 and not fail later with a confusing error.
  factory StartUploadRequest.fromJson(Map<String, dynamic> json) {
    if (json
        case {
          'filename': final String filename,
          'size': final int size,
          'sha256': final String sha256,
          'chunkSize': final int chunkSize,
        } when size >= 0 && chunkSize > 0) {
      return StartUploadRequest(
        filename: filename,
        size: size,
        sha256: sha256.toLowerCase(),
        chunkSize: chunkSize,
      );
    }
    throw const FormatException(
        'filename, size, sha256 and chunkSize are required');
  }

  Map<String, dynamic> toJson() => {
        'filename': filename,
        'size': size,
        'sha256': sha256,
        'chunkSize': chunkSize,
      };
}

/// `state` in `GET /v1/uploads/{id}/status`.
enum UploadState {
  inProgress('in_progress'),
  complete('complete'),
  failed('failed');

  const UploadState(this.wire);

  /// How the state is written in JSON.
  final String wire;

  static UploadState fromWire(String value) =>
      values.firstWhere((s) => s.wire == value,
          orElse: () => throw FormatException('Unknown state: $value'));
}
