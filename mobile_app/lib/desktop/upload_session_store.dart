import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../core/upload_models.dart';

/// One chunked upload, as the edge node remembers it.
class UploadSession {
  UploadSession._({
    required this.id,
    required this.filename,
    required this.size,
    required this.sha256,
    required this.chunkSize,
    required this.startedUtc,
    this.committedOffset = 0,
    this.bytesReceived = 0,
    this.state = UploadState.inProgress,
  });

  final String id;
  final String filename;
  final int size;
  final String sha256;
  int chunkSize;

  /// When the upload was first started, for the server log.
  final DateTime startedUtc;

  /// End of the last chunk that arrived completely. This is the `nextOffset`
  /// the phone is told.
  int committedOffset;

  /// Every byte that arrived for this file, counting repeats. Minus the file
  /// size, this is the number of bytes sent twice (experiment M3), measured on
  /// the edge node.
  int bytesReceived;

  UploadState state;

  factory UploadSession._fromJson(Map<String, dynamic> j) => UploadSession._(
        id: j['id'] as String,
        filename: j['filename'] as String,
        size: j['size'] as int,
        sha256: j['sha256'] as String,
        chunkSize: j['chunkSize'] as int,
        startedUtc: DateTime.parse(j['startedUtc'] as String),
        committedOffset: j['committedOffset'] as int,
        bytesReceived: j['bytesReceived'] as int,
        state: UploadState.fromWire(j['state'] as String),
      );

  Map<String, dynamic> _toJson() => {
        'id': id,
        'filename': filename,
        'size': size,
        'sha256': sha256,
        'chunkSize': chunkSize,
        'startedUtc': startedUtc.toIso8601String(),
        'committedOffset': committedOffset,
        'bytesReceived': bytesReceived,
        'state': state.wire,
      };
}

/// Remembers unfinished uploads on disk, so they survive a lost connection and
/// a restart of the edge node.
///
/// Each upload has two files: `<id>.part` holds the bytes and `<id>.json` holds
/// the [UploadSession].
///
/// The chunk endpoint (task T2) uses it like this:
///   - start:             openOrCreate, then answer with committedOffset
///   - chunk written:     chunkStored
///   - connection lost:   chunkInterrupted
///   - complete:          finish
class UploadSessionStore {
  UploadSessionStore(this.directory);

  final Directory directory;
  final Map<String, UploadSession> _sessions = {};
  Future<void> _lastSave = Future.value();

  File partFile(UploadSession s) => File(p.join(directory.path, '${s.id}.part'));
  File _infoFile(UploadSession s) =>
      File(p.join(directory.path, '${s.id}.json'));

  /// Loads what an earlier run left behind. Call once, before serving requests.
  Future<void> load() async {
    await directory.create(recursive: true);
    _sessions.clear();
    await for (final f in directory.list()) {
      if (f is! File || !f.path.endsWith('.json')) continue;
      final UploadSession s;
      try {
        s = UploadSession._fromJson(
            jsonDecode(await f.readAsString()) as Map<String, dynamic>);
      } on Object {
        continue; // unreadable record: the phone will start this file again
      }
      _sessions[s.id] = s;
      if (s.state == UploadState.inProgress) await _recoverAndSave(s);
    }
  }

  UploadSession? byId(String id) => _sessions[id];

  /// Returns the unfinished upload of the same file if there is one. That is
  /// how a phone resumes after its app was restarted and forgot the upload ID.
  Future<UploadSession> openOrCreate(StartUploadRequest r) async {
    for (final s in _sessions.values) {
      if (s.state == UploadState.inProgress &&
          s.filename == r.filename &&
          s.size == r.fileSize &&
          s.sha256 == r.sha256) {
        s.chunkSize = r.chunkSize; // the setting may have changed since
        await _save(s);
        return s;
      }
    }
    final s = UploadSession._(
      id: _newId(),
      filename: r.filename,
      size: r.fileSize,
      sha256: r.sha256,
      chunkSize: r.chunkSize,
      startedUtc: DateTime.now().toUtc(),
    );
    // Added before the first await, so a second request cannot slip in between
    // and create the same upload again.
    _sessions[s.id] = s;
    await partFile(s).create();
    await _save(s);
    return s;
  }

  /// A whole chunk of [length] bytes is in the .part file.
  Future<void> chunkStored(UploadSession s, int length) async {
    s.committedOffset += length;
    s.bytesReceived += length;
    await _save(s);
  }

  /// The connection was lost after [received] bytes of the current chunk.
  /// Close the .part file before calling this.
  Future<void> chunkInterrupted(UploadSession s, int received) async {
    s.bytesReceived += received;
    await _recoverAndSave(s);
  }

  /// Ends an upload. The caller has already moved or deleted the .part file.
  Future<void> finish(UploadSession s, UploadState state) async {
    s.state = state;
    await _save(s);
  }

  Future<void> _recoverAndSave(UploadSession s) async {
    s.committedOffset = await _recover(s);
    await _save(s);
  }

  // TODO: RUMETH - decide where an interrupted upload continues.
  //
  // WHY IT MATTERS
  // This decision produces the M3 result. The phone sends again everything
  // after the offset you return, so "bytes sent twice" is set here. If the
  // offset is wrong, the final SHA-256 check fails and the whole file has to be
  // sent again, which is worse than not resuming.
  //
  // WHAT YOU KNOW
  //   s.committedOffset   end of the last complete chunk, from the .json file
  //   partFile(s)         the bytes on disk, whose length may disagree
  //
  //   .part is longer      the connection was cut in the middle of a chunk, or
  //                        the edge node stopped after writing a chunk and
  //                        before saving the .json file
  //   .part is shorter     the computer lost power before the operating system
  //                        wrote its cached bytes to disk
  //   .part is missing     somebody cleaned the folder
  //   .part is longer than s.size     something is broken
  //
  // WHAT TO BUILD
  // Return the offset to continue from, and make the .part file exactly that
  // long. The next chunk is appended at the end, so leftover bytes would
  // corrupt the file.
  //
  // DECIDE
  //   Keep the half chunk that did arrive, or cut back to the last complete
  //   chunk? Keeping it re-sends almost nothing, and makes the cost of a cut
  //   nearly independent of chunk size. Cutting back is simpler to reason about
  //   and re-sends up to one chunk, so chunk size shows up in the M3 results.
  //   Both follow docs/api.md. Choose one, and note why for the report.
  //
  // TOOLS
  //   await file.exists()   await file.length()
  //   final raf = await file.open(mode: FileMode.append);
  //   await raf.truncate(n);   await raf.close();
  //   Windows cannot rename or delete a file that is still open. macOS and
  //   Linux can, so a missing close() may only fail on one of them.
  //
  // CHECK
  //   flutter test test/desktop/upload_session_store_test.dart
  Future<int> _recover(UploadSession s) async {
    return s.committedOffset; // trusts the record and never looks at the disk
  }

  /// Writes to a second file and then renames it, so a crash while saving
  /// leaves either the old record or the new one, never half of one.
  ///
  /// Saves run one after another. Two at once would share the temporary file.
  Future<void> _save(UploadSession s) {
    final save = _lastSave.then((_) => _write(s));
    _lastSave = save.catchError((_) {}); // one failure must not block the rest
    return save;
  }

  Future<void> _write(UploadSession s) async {
    final info = _infoFile(s);
    final tmp = File('${info.path}.tmp');
    await tmp.writeAsString(jsonEncode(s._toJson()), flush: true);
    await tmp.rename(info.path);
  }

  static String _newId() {
    final r = Random.secure();
    return List.generate(
        16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }
}
