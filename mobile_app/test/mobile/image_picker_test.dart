import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:photo_bridge/mobile/image_picker.dart';

void main() {
  testWidgets('on iOS photos keep their name and are not converted',
      (tester) async {
    final platform = _FakeFilePicker();
    final before = FilePickerPlatform.instance;
    FilePickerPlatform.instance = platform;
    addTearDown(() => FilePickerPlatform.instance = before);

    List<XFile>? sent;
    await tester.pumpWidget(
        MaterialApp(home: ImagePickerPage(onSend: (files) => sent = files)));
    await tester.tap(find.text('Choose photos'));
    await tester.pump();
    await tester.tap(find.text('Send to computer'));

    expect(platform.type, FileType.media);
    expect(platform.options!.assetRepresentationMode,
        DarwinAssetRepresentationMode.current);
    expect(platform.quality, 0, reason: 'above 0 would compress the photos');
    expect(sent!.single.name, 'IMG_0001.JPG');
    expect(sent!.single.path, _path);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}

// XFile takes the name from the path, so it needs this computer's separator.
final _path =
    ['tmp', 'some-id', 'IMG_0001.JPG'].join(Platform.pathSeparator);

class _FakeFilePicker extends FilePickerPlatform {
  FileType? type;
  DarwinOptions? options;
  int? quality;

  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    this.type = type;
    options = darwinOptions;
    quality = compressionQuality;
    return [_PickedFile()];
  }
}

final class _PickedFile extends PlatformFile {
  @override
  String get name => 'IMG_0001.JPG';
  @override
  Uri get uri => Uri.file(_path);
  @override
  XFile get xFile => XFile(_path, name: name);
  @override
  int? lengthSync() => 1;
  @override
  Future<int?> length() async => 1;
  @override
  Future<Uint8List> readAsBytes() => xFile.readAsBytes();
  @override
  Stream<Uint8List> readAsByteStream() => xFile.openRead();
}
