class Protocol {
  static const version = '0.1';
  static const defaultPort = 5000;

  static const healthPath = '/v1/health';
  static const photosPath = '/v1/photos';

  static const hRequestId = 'x-request-id';
  static const hFilename = 'x-filename';
  static const hSha256 = 'x-sha256';
  static const hPairingToken = 'x-pairing-token';
}