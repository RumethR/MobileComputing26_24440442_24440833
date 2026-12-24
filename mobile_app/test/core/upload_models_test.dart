import 'package:flutter_test/flutter_test.dart';
import 'package:photo_bridge/core/upload_models.dart';

void main() {
  test('a start request survives the trip through JSON', () {
    const sent = StartUploadRequest(
        filename: 'IMG_0001.MOV', fileSize: 10, sha256: 'ab', chunkSize: 4);
    expect(StartUploadRequest.fromJson(sent.toJson()).toJson(), sent.toJson());
  });

  test('a start request with a missing or invalid field is rejected', () {
    expect(() => StartUploadRequest.fromJson({'filename': 'a.jpg'}),
        throwsFormatException);
    expect(
        () => StartUploadRequest.fromJson(
            {'filename': 'a', 'fileSize': 1, 'sha256': 'x', 'chunkSize': 0}),
        throwsFormatException);
  });
}
