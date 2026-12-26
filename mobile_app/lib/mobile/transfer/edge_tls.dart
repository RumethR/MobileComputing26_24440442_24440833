import 'dart:io';

import 'package:crypto/crypto.dart';

/// SHA-256 of the certificate (DER), lowercase hex. The desktop shows the same.
String fingerprintOf(X509Certificate certificate) =>
    '${sha256.convert(certificate.der)}';

/// Trusts no authority, so every certificate reaches the fingerprint check.
SecurityContext _noAuthorities() => SecurityContext(withTrustedRoots: false);

/// A client that accepts only the certificate with [fingerprint], or none at
/// all if it is null. The check runs during the handshake, so the pairing code
/// and the photos are never sent to another computer.
///
/// The host name is not checked: the address of the computer can change, and
/// the fingerprint already says which computer it is.
HttpClient pinnedHttpClient(String? fingerprint) =>
    HttpClient(context: _noAuthorities())
      ..badCertificateCallback =
          (certificate, _, _) => fingerprintOf(certificate) == fingerprint;

/// The fingerprint of the certificate used at [host], for the user to compare
/// with the one on the computer. Only the handshake is done, nothing is sent.
Future<String> readFingerprint(String host, int port) async {
  final socket = await SecureSocket.connect(
    host,
    port,
    context: _noAuthorities(),
    onBadCertificate: (_) => true, // only looked at here, not trusted
    timeout: const Duration(seconds: 5),
  ).timeout(const Duration(seconds: 8),
      onTimeout: () => throw const SocketException('No answer in time'));
  try {
    return fingerprintOf(socket.peerCertificate!);
  } finally {
    socket.destroy();
  }
}
