/// Body of `POST /v1/uploads`: what the phone promises to send.
class StartUploadRequest {
  const StartUploadRequest({
    required this.filename,
    required this.fileSize,
    required this.sha256,
    required this.chunkSize,
  });

  final String filename;
  final int fileSize;
  final String sha256;
  final int chunkSize;

  /// Throws [FormatException] if a field is missing or has the wrong type, so
  /// the server answer 400.
  factory StartUploadRequest.fromJson(Map<String, dynamic> json) {
    if (json
        case {
          'filename': final String filename,
          'fileSize': final int fileSize,
          'sha256': final String sha256,
          'chunkSize': final int chunkSize,
        } when fileSize >= 0 && chunkSize > 0) {
      return StartUploadRequest(
        filename: filename,
        fileSize: fileSize,
        sha256: sha256.toLowerCase(),
        chunkSize: chunkSize,
      );
    }
    throw const FormatException(
        'filename, size, sha256 and chunkSize are required');
  }

  Map<String, dynamic> toJson() => {
        'filename': filename,
        'fileSize': fileSize,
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
