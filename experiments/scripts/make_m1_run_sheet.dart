// Writes the M1 run sheet: 3 chunk sizes x 3 parallel settings x 5 repeats.
//
//   dart experiments/scripts/make_m1_run_sheet.dart > experiments/m1_run_sheet.csv
//
// The order is shuffled inside each repeat, not over all 45 runs. Every setting
// then runs once before any runs again, so Wi-Fi that slowly gets better or
// worse affects all settings about equally. The seed is fixed, so the same
// sheet can be made again.
import 'dart:io';
import 'dart:math';

void main() {
  const chunkSizes = [256 << 10, 1 << 20, 4 << 20];
  const parallel = [1, 2, 4];
  const repeats = 5;
  final random = Random(4302);

  stdout.write('run,repeat,mode,chunk_size,parallel,'
      'started_utc,ended_utc,valid,notes\n');
  var run = 0;
  for (var repeat = 1; repeat <= repeats; repeat++) {
    final settings = [
      for (final c in chunkSizes)
        for (final n in parallel) (c, n),
    ]..shuffle(random);
    for (final (c, n) in settings) {
      stdout.write('${++run},$repeat,chunked,$c,$n,,,,\n');
    }
  }
}
