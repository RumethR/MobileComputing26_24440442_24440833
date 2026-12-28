import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

/// Copies one stored file to a cloud service. Throws if it did not arrive.
abstract interface class CloudUploader {
  Future<void> upload(File file);
}

/// Thrown by a [CloudUploader] that knows more about the failure. Any other
/// exception (no network, for example) is retried with the normal delay.
class CloudUploadException implements Exception {
  /// Trying again would give the same answer.
  const CloudUploadException.permanent(this.message)
      : permanent = true,
        minimumDelay = Duration.zero;

  const CloudUploadException.temporary(this.message,
      {this.minimumDelay = Duration.zero})
      : permanent = false;

  final String message;
  final bool permanent;
  final Duration minimumDelay;

  @override
  String toString() => message;
}

/// One stored file that still has to reach the cloud.
class CloudItem {
  CloudItem._(this.name, {this.attempts = 0, this.failed = false, this.error});

  /// Name inside the storage folder. Stored names are never reused.
  final String name;
  int attempts;

  /// Given up after a permanent error. It stays listed so the user can see it.
  bool failed;
  String? error;

  DateTime _notBefore = DateTime.fromMillisecondsSinceEpoch(0);

  factory CloudItem._fromJson(Map<String, dynamic> j) =>
      CloudItem._(j['name'] as String,
          attempts: j['attempts'] as int,
          failed: j['failed'] as bool,
          error: j['error'] as String?);

  Map<String, dynamic> _toJson() =>
      {'name': name, 'attempts': attempts, 'failed': failed, 'error': error};
}

/// Sends stored files to the cloud, one at a time, after the phone's transfer
/// is finished. It only ever reads the stored files, so nothing that goes wrong
/// here can damage or remove a photo.
///
/// One at a time, because Google asks that calls which create media items for
/// the same user never run in parallel.
///
/// The list is saved after every change and survives a restart. If the edge
/// node stops right after an upload, that file is sent again. This is harmless:
/// Google Photos treats the same bytes as the same item.
class CloudQueue {
  CloudQueue({
    required this.storageDir,
    required this.stateFile,
    required this.uploader,
    this.delay = backoff,
    this.onChanged,
  });

  final Directory storageDir;
  final File stateFile;
  final CloudUploader uploader;

  /// How long to wait after the given number of failed attempts.
  final Duration Function(int attempts) delay;

  /// Called whenever [items] changed, so the screen can follow.
  final void Function()? onChanged;

  final List<CloudItem> _items = [];
  Completer<void> _wake = Completer();
  Future<void>? _worker;
  bool _stopping = false;

  List<CloudItem> get items => List.unmodifiable(_items);

  /// 1 s, 2 s, 4 s … up to an hour, plus up to a quarter at random, so files
  /// that failed together do not all come back at the same moment.
  static Duration backoff(int attempts) {
    final seconds = min(1 << min(attempts - 1, 12), 3600);
    return Duration(
        milliseconds: (seconds * 1000 * (1 + Random().nextDouble() / 4)).round());
  }

  /// Loads the saved list and starts sending.
  Future<void> start() async {
    if (_worker != null) return;
    _stopping = false;
    _items.clear();
    if (await stateFile.exists()) {
      final saved = jsonDecode(await stateFile.readAsString()) as List;
      _items.addAll(
          saved.map((j) => CloudItem._fromJson(j as Map<String, dynamic>)));
    }
    _worker = _run();
  }

  /// Starts no other file. Completes when the upload in progress has ended and
  /// the list is saved.
  Future<void> stop() async {
    _stopping = true;
    _signal();
    await _worker;
    _worker = null;
    await _lastSave.catchError((_) {}); // the list on disk is complete now
  }

  Future<void> add(File stored) async {
    _items.add(CloudItem._(p.basename(stored.path)));
    await _save();
    _signal();
  }

  /// Tries every waiting file now instead of after its delay, for example
  /// because the user has just signed in.
  void retryNow() {
    for (final item in _items) {
      item._notBefore = DateTime.fromMillisecondsSinceEpoch(0);
    }
    _signal();
  }

  /// Empties the list, because the stored files are gone. Stop the queue first.
  Future<void> clear() async {
    if (_items.isEmpty && !await stateFile.exists()) return;
    _items.clear();
    await _save();
  }

  /// Tries files that had a permanent error once more, on the user's request.
  Future<void> retryFailed() async {
    for (final item in _items.where((i) => i.failed)) {
      item
        ..failed = false
        ..attempts = 0
        .._notBefore = DateTime.fromMillisecondsSinceEpoch(0);
    }
    await _save();
    _signal();
  }

  Future<void> _run() async {
    while (!_stopping) {
      final item = _nextItem();
      final wait = item?._notBefore.difference(DateTime.now());
      if (item == null || wait! > Duration.zero) {
        // Nothing to do yet: sleep until a file is due or something changes.
        final timer = wait == null ? null : Timer(wait, _signal);
        await _wake.future;
        timer?.cancel();
        _wake = Completer();
        continue;
      }
      await _send(item);
    }
  }

  /// The file that is due first. A file that keeps failing waits, and the
  /// others go ahead of it.
  CloudItem? _nextItem() {
    CloudItem? first;
    for (final item in _items) {
      if (item.failed) continue;
      if (first == null || item._notBefore.isBefore(first._notBefore)) {
        first = item;
      }
    }
    return first;
  }

  Future<void> _send(CloudItem item) async {
    try {
      final file = File(p.join(storageDir.path, item.name));
      if (!await file.exists()) {
        throw const CloudUploadException.permanent(
            'The file is no longer in the storage folder');
      }
      await uploader.upload(file);
      _items.remove(item);
    } on Exception catch (e) {
      item
        ..attempts += 1
        ..error = '$e';
      var wait = delay(item.attempts);
      if (e is CloudUploadException) {
        item.failed = e.permanent;
        if (e.minimumDelay > wait) wait = e.minimumDelay;
      }
      item._notBefore = DateTime.now().add(wait);
    }
    try {
      await _save();
    } on IOException {
      // The next save writes the whole list again. Sending must go on.
    }
  }

  void _signal() {
    if (!_wake.isCompleted) _wake.complete();
  }

  Future<void> _lastSave = Future.value();

  /// Written to a second file and renamed, so a crash cannot leave half a list.
  /// Saves run one after another, because they share that second file.
  Future<void> _save() {
    onChanged?.call();
    return _lastSave = _lastSave.catchError((_) {}).then((_) async {
      final tmp = File('${stateFile.path}.tmp');
      await tmp.writeAsString(
          jsonEncode([for (final i in _items) i._toJson()]),
          flush: true);
      await tmp.rename(stateFile.path);
    });
  }
}
