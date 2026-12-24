/// The API contract in code. Both sides import this, so a path or header can
/// never be spelled differently on the phone and on the edge node.
/// The full description of each endpoint is in docs/api.md.
class Protocol {
  static const version = '0.1';
  static const defaultPort = 5000;

  static const healthPath = '/v1/health';
  static const photosPath = '/v1/photos';
  static const manifestPath = '/v1/manifest';
  static const uploadsPath = '/v1/uploads';

  static String chunksPath(String uploadId) => '$uploadsPath/$uploadId/chunks';
  static String statusPath(String uploadId) => '$uploadsPath/$uploadId/status';
  static String completePath(String uploadId) =>
      '$uploadsPath/$uploadId/complete';

  static const hRequestId = 'x-request-id';
  static const hFilename = 'x-filename';
  static const hSha256 = 'x-sha256';
  static const hPairingToken = 'x-pairing-token';
}
