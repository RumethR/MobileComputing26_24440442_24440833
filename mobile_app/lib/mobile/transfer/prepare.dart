import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'transfer_types.dart';

/// Reads the size and SHA-256 of a picked file, so it is ready to send.
Future<TransferItem> prepareItem(File file, String name) async => TransferItem(
      file: file,
      name: name,
      size: await file.length(),
      sha256: await hashFile(file.path),
      requestId: newRequestId(),
    );

/// The file is hashed piece by piece as it is read, so a large video never has
/// to fit in memory. Hashing keeps the CPU busy, so it runs in an isolate (a
/// second thread) and the screen stays smooth.
Future<String> hashFile(String path) => Isolate.run(
    () async => '${await sha256.bind(File(path).openRead()).first}');

/// 32 random hex digits. The two logs are merged by this ID.
String newRequestId() {
  final random = Random.secure();
  return [
    for (var i = 0; i < 16; i++)
      random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();
}
