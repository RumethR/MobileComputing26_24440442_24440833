// Runs the real phone code against the real edge node on this machine. A small
// proxy in between can cut the connection, like Wi-Fi being switched off.

import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:photo_bridge/core/upload_models.dart';
import 'package:photo_bridge/desktop/edge_server.dart';
import 'package:photo_bridge/mobile/transfer/chunked_uploader.dart';
import 'package:photo_bridge/mobile/transfer/client_log.dart';
import 'package:photo_bridge/mobile/transfer/prepare.dart';
import 'package:photo_bridge/mobile/transfer/retry.dart';
import 'package:photo_bridge/mobile/transfer/transfer_settings.dart';
import 'package:photo_bridge/mobile/transfer/transfer_types.dart';
import 'package:photo_bridge/mobile/transfer/upload_api.dart';
import 'package:photo_bridge/mobile/transfer/whole_uploader.dart';

/// Passes bytes on to the edge node until [cutAfter] bytes went through.
class CuttingProxy {
  CuttingProxy(this.target);

  int target;
  int? cutAfter;

  /// false: both sides are told. true: silence, and neither side is told.
  bool silent = false;

  int _passed = 0;
  late final ServerSocket _server;
  final List<Socket> _sockets = [];
  int get port => _server.port;

  Future<void> start() async {
    _server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((phone) async {
      final Socket edge;
      try {
        edge = await Socket.connect('127.0.0.1', target);
      } on SocketException {
        phone.destroy();
        return;
      }
      _sockets.addAll([phone, edge]);
      for (final s in [phone, edge]) {
        s.done.ignore();
      }
      var dead = false;
      phone.listen((data) {
        if (dead) return;
        _passed += data.length;
        if (cutAfter case final limit? when _passed > limit) {
          cutAfter = null;
          dead = true;
          if (!silent) {
            phone.destroy();
            edge.destroy();
          }
          return;
        }
        edge.add(data);
      }, onError: (_) => edge.destroy(), onDone: edge.destroy);
      edge.listen((data) {
        if (!dead) phone.add(data);
      }, onError: (_) => phone.destroy(), onDone: () {
        if (!dead) phone.destroy();
      });
    });
  }

  Future<void> stop() async {
    await _server.close();
    for (final s in _sockets) {
      s.destroy();
    }
  }
}

void main() {
  const mb = 1 << 20;
  const code = '012345';
  const retry = RetryPolicy(delays: [Duration(milliseconds: 50)]);

  late Directory root;
  late EdgeServer server;
  late CuttingProxy proxy;
  late UploadApi api;

  EdgeServer newServer() => EdgeServer(
        storageDir: p.join(root.path, 'storage'),
        resultsDir: p.join(root.path, 'results'),
        pairingToken: code,
      );

  UploadApi newApi([String pairing = code]) => UploadApi(EdgeConnection(
      baseUri: Uri.parse('http://127.0.0.1:${proxy.port}'),
      pairingToken: pairing));

  setUp(() async {
    root = await Directory.systemTemp.createTemp('end_to_end');
    server = newServer();
    await server.start(port: 0);
    proxy = CuttingProxy(server.port!);
    await proxy.start();
    api = newApi();
  });

  tearDown(() async {
    api.close();
    await proxy.stop();
    await server.stop();
    await root.delete(recursive: true);
  });

  Future<TransferItem> video(int size, {String name = 'IMG_0001.MOV'}) async {
    final random = Random(1);
    final dir = await Directory(p.join(root.path, 'phone')).create();
    final file = await File(p.join(dir.path, 'video'))
        .writeAsBytes([for (var i = 0; i < size; i++) random.nextInt(256)]);
    return prepareItem(file, name);
  }

  Future<void> expectStored(TransferItem item, {String? as}) async {
    final stored = File(p.join(root.path, 'storage', as ?? item.name));
    expect(await hashFile(stored.path), item.sha256);
  }

  /// The rows of server_log.csv, each as column name to value.
  Future<List<Map<String, String>>> serverLog() async {
    await server.stop();
    final lines = await File(p.join(root.path, 'results', 'server_log.csv'))
        .readAsLines();
    final names = lines.first.split(',');
    return [
      for (final line in lines.skip(1)) Map.fromIterables(names, line.split(','))
    ];
  }

  test('connect: right code, wrong code, wrong address', () async {
    await api.checkConnection('r');
    final wrong = newApi('999999');
    await expectLater(
        wrong.checkConnection('r'),
        throwsA(isA<EdgeApiException>()
            .having(describeError, 'message', contains('pairing code'))));
    wrong.close();
    await server.stop();
    await expectLater(api.checkConnection('r'), throwsA(isA<IOException>()));
  });

  test('whole file, with a name a header cannot hold', () async {
    final item = await video(3 * mb, name: 'පින්තූර 1.MOV');
    final outcome = await WholeUploader(api, retry: retry).upload(item);
    expect(outcome.result, TransferResult.ok, reason: outcome.message);
    expect(outcome.bytesSent, item.size);
    await expectStored(item);
  });

  test('a hash mismatch is reported and nothing is stored', () async {
    final item = await video(mb);
    final wrong = TransferItem(
        file: item.file,
        name: item.name,
        size: item.size,
        sha256: 'a' * 64,
        requestId: item.requestId);
    for (final uploader in [
      WholeUploader(api, retry: retry),
      ChunkedUploader(api, chunkSize: mb, retry: retry),
    ]) {
      expect((await uploader.upload(wrong)).result, TransferResult.hashMismatch);
    }
    final files = Directory(p.join(root.path, 'storage'))
        .listSync(recursive: true)
        .where((f) => !f.path.endsWith('.json') && f is File);
    expect(files, isEmpty);
  });

  group('chunk manager', () {
    Future<StartReply> start(TransferItem item, {String? sha256}) => api.start(
        StartUploadRequest(
            filename: item.name,
            fileSize: item.size,
            sha256: sha256 ?? item.sha256,
            chunkSize: mb),
        item.requestId);

    test('stores chunks in order, and answers 409 to a wrong offset', () async {
      final item = await video(2 * mb + 5);
      final bytes = await item.file.readAsBytes();
      final id = (await start(item)).uploadId!;
      Future<ChunkReply> put(int from, int to) => api.putChunk(
          id, from, Uint8List.sublistView(bytes, from, to), item.requestId);

      expect((await put(0, mb)).nextOffset, mb);
      for (final (from, to) in [(0, mb), (2 * mb, 2 * mb + 5)]) {
        final wrong = await put(from, to);
        expect(wrong.accepted, isFalse);
        expect(wrong.nextOffset, mb);
      }
      await expectLater(
          api.complete(id, item.requestId),
          throwsA(isA<EdgeApiException>()
              .having((e) => e.status, 'status', HttpStatus.conflict)));

      expect((await put(mb, 2 * mb)).nextOffset, 2 * mb);
      expect((await put(2 * mb, 2 * mb + 5)).nextOffset, item.size);
      expect(await api.complete(id, item.requestId), isTrue);
      expect(await api.complete(id, item.requestId), isTrue,
          reason: 'asking again after a lost answer changes nothing');
      await expectStored(item);

      final row = (await serverLog()).single;
      expect(row['request_id'], item.requestId);
      expect(row['upload_id'], id);
      expect(row['chunk_size'], '$mb');
      expect(row['bytes_received'], '${item.size + mb + 5}',
          reason: 'the two refused chunks count too');
    });

    test('a corrupted file answers 422 and is not stored', () async {
      final item = await video(1000);
      final id = (await start(item, sha256: 'a' * 64)).uploadId!;
      await api.putChunk(id, 0, await item.file.readAsBytes(), item.requestId);
      expect(await api.complete(id, item.requestId), isFalse);
      expect(File(p.join(root.path, 'storage', item.name)).existsSync(), false);
      expect((await serverLog()).single['verified'], 'false');
    });
  });

  for (final chunkSize in TransferSettings.chunkSizes) {
    test('chunks of ${chunkSize >> 10} KB', () async {
      final item = await video(5 * mb + 123);
      final outcome =
          await ChunkedUploader(api, chunkSize: chunkSize, retry: retry)
              .upload(item);
      expect(outcome.result, TransferResult.ok, reason: outcome.message);
      expect(outcome.bytesSent, item.size);
      await expectStored(item);
      final row = (await serverLog()).single;
      expect(row['request_id'], item.requestId);
      expect(row['chunk_size'], '$chunkSize');
    });
  }

  for (final silent in [false, true]) {
    final kind = silent ? 'a silent cut' : 'a cut';

    test('chunked upload resumes after $kind', () async {
      final item = await video(6 * mb);
      proxy
        ..cutAfter = 3 * mb + mb ~/ 2
        ..silent = silent;
      final outcome =
          await ChunkedUploader(api, chunkSize: mb, retry: retry).upload(item);
      expect(outcome.result, TransferResult.ok, reason: outcome.message);
      expect(outcome.retries, greaterThan(0));
      expect(outcome.resumedUtc!.isAfter(outcome.cutUtc!), isTrue);
      await expectStored(item);
      expect(outcome.bytesSent - item.size, inInclusiveRange(1, mb),
          reason: 'the phone counts the whole chunk that was cut');
      expect((await serverLog()).single['bytes_received'], '${item.size}',
          reason: 'the half chunk was kept, so nothing arrived twice');
    });

    test('whole upload starts again after $kind', () async {
      final item = await video(6 * mb);
      proxy
        ..cutAfter = 3 * mb + mb ~/ 2
        ..silent = silent;
      final outcome = await WholeUploader(api, retry: retry).upload(item);
      expect(outcome.result, TransferResult.ok, reason: outcome.message);
      await expectStored(item);
      expect(outcome.bytesSent - item.size, greaterThan(3 * mb));
    });
  }

  test('an upload goes on after the edge node restarts', () async {
    final item = await video(6 * mb);
    var restarted = false;
    final outcome = await ChunkedUploader(api,
            chunkSize: 256 << 10,
            retry: const RetryPolicy(delays: [Duration(milliseconds: 200)]))
        .upload(item, onProgress: (done, _) async {
      if (restarted || done < 3 * mb) return;
      restarted = true;
      await server.stop();
      server = newServer();
      await server.start(port: 0);
      proxy.target = server.port!;
    });
    expect(restarted, isTrue);
    expect(outcome.result, TransferResult.ok, reason: outcome.message);
    expect(outcome.bytesSent, lessThan(item.size + mb));
    await expectStored(item);
  });

  test('an upload goes on after the phone app restarts', () async {
    final item = await video(4 * mb);
    proxy.cutAfter = 2 * mb + 1000;
    final first = await ChunkedUploader(api,
            chunkSize: 256 << 10, retry: const RetryPolicy(maxFailures: 0))
        .upload(item);
    expect(first.result, TransferResult.failed);

    final again = await prepareItem(item.file, item.name); // a new request ID
    final second =
        await ChunkedUploader(api, chunkSize: 256 << 10, retry: retry)
            .upload(again);
    expect(second.result, TransferResult.ok, reason: second.message);
    expect(second.bytesSent, lessThan(item.size * 0.6));
    await expectStored(item);
  });

  test('the phone log row carries the settings and the request ID', () async {
    final item = await video(mb);
    const settings =
        TransferSettings(mode: UploadMode.whole, chunkSize: 256 << 10);
    final log = ClientLog(File(p.join(root.path, 'client_log.csv')));
    await LoggingUploader(
            WholeUploader(api, retry: retry),
            log: log,
            settings: settings,
            parallel: 1)
        .upload(item);
    final lines = await log.file.readAsLines();
    expect(lines.first, ClientLog.header);
    final row = lines[1].split(',');
    expect(row, hasLength(ClientLog.header.split(',').length));
    expect(row.sublist(0, 6),
        [item.requestId, item.name, '$mb', 'whole', '', '1']);
    expect(row.sublist(8), ['ok', '$mb', '0', '', '']);
  });
}
