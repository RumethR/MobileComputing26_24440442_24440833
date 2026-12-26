import 'package:flutter/material.dart';
import 'package:photo_bridge/mobile/connect_page.dart';
import 'package:photo_bridge/mobile/image_picker.dart';

class MobileHome extends StatelessWidget {
  const MobileHome({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: "Photo Bridge",
      theme: ThemeData(
        colorSchemeSeed: PbColors.primary,
        scaffoldBackgroundColor: PbColors.background,
      ),
      home: const ConnectPage(),
    );
  }
}
