import 'dart:io';
import 'package:flutter/material.dart';
import 'desktop/desktop_home.dart';
import 'mobile/mobile_home.dart';

void main() => runApp(const PhotoBridge());

class PhotoBridge extends StatelessWidget {
  const PhotoBridge({super.key});
  bool get _isDesktop =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Photo Bridge',
        home: _isDesktop ? const DesktopHome() : const MobileHome(),
      );
}