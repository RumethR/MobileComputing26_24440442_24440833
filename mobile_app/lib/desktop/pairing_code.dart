import 'dart:math';

/// A new 6-digit pairing code, kept as text so leading zeros survive.
///
/// [Random.secure] asks the operating system for randomness. Plain [Random] is
/// seeded and predictable, so it must not be used for anything secret.
String newPairingCode([Random? random]) {
  final r = random ?? Random.secure();
  return List.generate(6, (_) => r.nextInt(10)).join();
}
