import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:photo_bridge/desktop/cloud/cloud_queue.dart';
import 'package:photo_bridge/desktop/cloud/google_photos_uploader.dart';

void main() {
  late Directory root;
  late File photo;
  late HttpServer google;
  late GooglePhotosUploader uploader;

  final uploads = <List<int>>[];
  final created = <Map<String, dynamic>>[];
  var uploadStatus = 200;
  var createStatus = 200;
  var itemStatus = <String, Object>{'message': 'Success'};

  setUp(() async {
    uploads.clear();
    created.clear();
    uploadStatus = createStatus = 200;
    itemStatus = {'message': 'Success'};
    root = await Directory.systemTemp.createTemp('google_test');
    photo = await File(p.join(root.path, 'IMG_1.JPG')).writeAsBytes([1, 2, 3]);
    google = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    google.listen((req) async {
      expect(req.headers.value('authorization'), 'Bearer t');
      final body = await req.fold(<int>[], (a, b) => a..addAll(b));
      if (req.uri.path == '/v1/uploads') {
        expect(req.headers.value('x-goog-upload-protocol'), 'raw');
        expect(req.headers.value('x-goog-upload-content-type'), 'image/jpeg');
        uploads.add(body);
        req.response
          ..statusCode = uploadStatus
          ..write('token-${uploads.length}');
      } else {
        expect(req.uri.path, '/v1/mediaItems:batchCreate');
        created.add(jsonDecode(utf8.decode(body)) as Map<String, dynamic>);
        req.response
          ..statusCode = createStatus
          ..write(jsonEncode({
            'newMediaItemResults': [
              {'uploadToken': 'x', 'status': itemStatus},
            ],
          }));
      }
      await req.response.close();
    });
    uploader = GooglePhotosUploader(
        accessToken: () async => 't',
        baseUri: Uri.parse('http://127.0.0.1:${google.port}'));
  });

  tearDown(() async {
    uploader.close();
    await google.close(force: true);
    await root.delete(recursive: true);
  });

  Matcher fails({required bool permanent}) => throwsA(
      isA<CloudUploadException>().having((e) => e.permanent, 'permanent', permanent));

  test('the bytes are sent and an item is created from the token', () async {
    await uploader.upload(photo);
    expect(uploads, [[1, 2, 3]]);
    expect(created.single['newMediaItems'], [
      {
        'simpleMediaItem': {'fileName': 'IMG_1.JPG', 'uploadToken': 'token-1'},
      },
    ]);
  });

  test('if only creating the item fails, the bytes are not sent again',
      () async {
    createStatus = 500;
    await expectLater(uploader.upload(photo), fails(permanent: false));
    createStatus = 200;
    await uploader.upload(photo);
    expect(uploads, hasLength(1));
    expect(created, hasLength(2));
  });

  test('too many requests means waiting at least 30 seconds', () async {
    uploadStatus = 429;
    await expectLater(
        uploader.upload(photo),
        throwsA(isA<CloudUploadException>().having(
            (e) => e.minimumDelay, 'delay', const Duration(seconds: 30))));
  });

  test('a rejected request is permanent, an expired sign-in is not', () async {
    uploadStatus = 400;
    await expectLater(uploader.upload(photo), fails(permanent: true));
    uploadStatus = 401;
    await expectLater(uploader.upload(photo), fails(permanent: false));
  });

  test('closing breaks off an upload that gets no answer', () async {
    final silent = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => silent.close(force: true));
    final asked = silent.first; // never answered
    final stuck = GooglePhotosUploader(
        accessToken: () async => 't',
        baseUri: Uri.parse('http://127.0.0.1:${silent.port}'));
    final result = expectLater(stuck.upload(photo), throwsA(isA<Exception>()));
    await asked;
    stuck.close();
    await result.timeout(const Duration(seconds: 5));
    await expectLater(stuck.upload(photo), fails(permanent: false));
  });

  test('an item can fail inside a successful answer', () async {
    itemStatus = {'code': 13, 'message': 'Internal error'};
    await expectLater(uploader.upload(photo), fails(permanent: false));
    itemStatus = {'code': 3, 'message': 'Invalid'};
    await expectLater(uploader.upload(photo), fails(permanent: true));
  });
}
