// The phone app for the experiment runs. It uses the address and pairing code
// that the normal app connected with last, so connect there once first.
//
//   flutter run -t lib/main_experiment.dart
import 'dart:io';

import 'package:flutter/material.dart';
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
  runApp(
    MaterialApp(
      title: 'Photo Bridge experiments',
      theme: ThemeData(colorSchemeSeed: PbColors.primary),
      home: connection == null
          ? const Scaffold(
              body: Center(
                child: Text('Connect once in the normal app first.'),
              ),
            )
          : _ChoicePage(connection: connection, documents: documents),
    ),
  );
}

/// Which experiment to do. Each one keeps its own log and progress.
class _ChoicePage extends StatelessWidget {
  const _ChoicePage({required this.connection, required this.documents});

  final EdgeConnection connection;
  final Directory documents;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Photo Bridge experiments')),
      body: ListView(
        children: [
          for (final (experiment, text) in [
            (m1, 'M1: chunk size and parallel files. Pick four videos.'),
            (m3, 'M3: resume after a cut. Pick one large video.'),
            (m2, 'M2: skip stored files. Pick an even number of photos.'),
          ])
            ListTile(
              title: Text(text),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _pick(context, experiment),
            ),
        ],
      ),
    );
  }

  void _pick(BuildContext context, Experiment experiment) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => ImagePickerPage(
          connectedTo: connection.baseUri.host,
          onSend: (files) => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => ExperimentPage(
                runner: ExperimentRunner(
                  connection: connection,
                  files: [for (final f in files) (f.name, File(f.path))],
                  experiment: experiment,
                  directory: documents,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
