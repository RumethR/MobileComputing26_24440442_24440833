// Entry point for the desktop client (edge node).
import 'package:flutter/material.dart';
import 'package:photo_bridge/desktop/desktop_home.dart';

void main() => runApp(const PhotoBridgeDesktop());

class PhotoBridgeDesktop extends StatelessWidget {
  const PhotoBridgeDesktop({super.key});

  @override
  Widget build(BuildContext context) => const MaterialApp(
        title: 'Photo Bridge',
        home: DesktopHome(),
      );
}
