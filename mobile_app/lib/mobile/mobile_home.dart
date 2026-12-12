import 'package:flutter/material.dart';
import 'package:photo_bridge/mobile/image_picker.dart';

class MobileHome extends StatelessWidget {
  const MobileHome({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: "Photo Bridge",
      home: Scaffold(
        appBar: AppBar(title: const Text("Photo Bridge Dashboard")),
        body: const Center(
          child: ImagePickerPage(),
        ),
      ),
    );
  }
}