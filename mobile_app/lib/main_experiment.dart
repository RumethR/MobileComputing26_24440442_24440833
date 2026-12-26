// The phone app for the experiment runs. It uses the address and pairing code
// that the normal app connected with last, so connect there once first.
//
//   flutter run -t lib/main_experiment.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'mobile/experiment/experiment_page.dart';
import 'mobile/experiment/experiment_plan.dart';
import 'mobile/experiment/experiment_runner.dart';
import 'mobile/image_picker.dart';
import 'mobile/transfer/transfer_types.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  final host = prefs.getString('edge_host');
  final port = int.tryParse(prefs.getString('edge_port') ?? '');
  final documents = await getApplicationDocumentsDirectory();
  final connection = host == null || port == null
      ? null
      : EdgeConnection(
          baseUri: Uri(scheme: 'http', host: host, port: port),
          pairingToken: prefs.getString('edge_code'),
        );
  runApp(MaterialApp(
    title: 'Photo Bridge experiments',
    theme: ThemeData(colorSchemeSeed: PbColors.primary),
    home: connection == null
        ? const Scaffold(
            body: Center(
              child: Text('Connect once in the normal app first.'),
            ),
          )
        : Builder(
            builder: (context) => ImagePickerPage(
              connectedTo: host,
              onSend: (files) => _open(context, connection, documents, files),
            ),
          ),
  ));
}

void _open(BuildContext context, EdgeConnection connection,
    Directory documents, List<XFile> files) {
  Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => ExperimentPage(
      firstBatch: m1FirstBatch,
      runner: ExperimentRunner(
        connection: connection,
        files: [for (final f in files) (f.name, File(f.path))],
        plan: m1Plan,
        directory: documents,
      ),
    ),
  ));
}
