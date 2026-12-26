import 'dart:io';
import 'dart:isolate';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// The edge node's self-signed certificate and private key.
///
/// It is made once and then kept, because the phone trusts exactly this
/// certificate. A new one would look like an impostor.
///
/// The files belong in the app's own data folder, not next to the photos: that
/// folder gets shared and copied, and the key must stay on this computer.
class TlsIdentity {
  TlsIdentity._(this.context, this.fingerprint);

  final SecurityContext context;

  /// SHA-256 of the certificate (DER), lowercase hex. The phone compares it
  /// with the certificate it is shown, since no authority vouches for it.
  final String fingerprint;

  static Future<TlsIdentity> loadOrCreate(Directory directory) async {
    final certFile = File(p.join(directory.path, 'edge_cert.pem'));
    final keyFile = File(p.join(directory.path, 'edge_key.pem'));
    if (!await certFile.exists() || !await keyFile.exists()) {
      await directory.create(recursive: true);
      final (cert, key) = await Isolate.run(_generate); // keeps the UI smooth
      await keyFile.writeAsString(key, flush: true);
      await certFile.writeAsString(cert, flush: true);
    }
    final cert = await certFile.readAsString();
    // Dart accepts TLS 1.2 and 1.3 by default. iOS 15 needs 1.2 to stay on.
    final context = SecurityContext()
      ..useCertificateChainBytes(await certFile.readAsBytes())
      ..usePrivateKeyBytes(await keyFile.readAsBytes());
    final der = CryptoUtils.getBytesFromPEMString(cert);
    return TlsIdentity._(context, '${sha256.convert(der)}');
  }

  /// Elliptic curve P-256: as strong as RSA 3072, but made in milliseconds, and
  /// the handshake is cheaper for the edge node.
  static (String, String) _generate() {
    final pair = CryptoUtils.generateEcKeyPair();
    final key = pair.privateKey as ECPrivateKey;
    final csr = X509Utils.generateEccCsrPem(
        {'CN': 'Photo Bridge edge node'}, key, pair.publicKey as ECPublicKey);
    return (
      X509Utils.generateSelfSignedCertificate(key, csr, 3650),
      CryptoUtils.encodeEcPrivateKeyToPem(key),
    );
  }
}
