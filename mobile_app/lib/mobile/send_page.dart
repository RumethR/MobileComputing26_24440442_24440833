import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'sync_progress_view.dart';
import 'transfer/chunked_uploader.dart';
import 'transfer/client_log.dart';
import 'transfer/manifest_client.dart';
import 'transfer/prepare.dart';
import 'transfer/routing_uploader.dart';
import 'transfer/sync_controller.dart';
import 'transfer/transfer_settings.dart';
import 'transfer/transfer_types.dart';
import 'transfer/upload_api.dart';
import 'transfer/whole_uploader.dart';

/// Hashes the picked files, sends them and shows what happened to each one.
class SendPage extends StatefulWidget {
  const SendPage({super.key, required this.connection, required this.files});

  final EdgeConnection connection;
  final List<XFile> files;

  @override
  State<SendPage> createState() => _SendPageState();
}

class _SendPageState extends State<SendPage> {
  late final UploadApi _api = UploadApi(widget.connection);
  late final ManifestClient _manifest = ManifestClient(widget.connection);
  SyncController? _controller;
  File? _logFile;
  String? _error;
  int _prepared = 0;
  bool _finished = false;
  final List<String> _results = [];

  @override
  void initState() {
    super.initState();
    _run();
  }

  @override
  void dispose() {
    _controller?.dispose();
    _api.close();
    _manifest.close();
    super.dispose();
  }

  Future<void> _run() async {
    try {
      final settings = await TransferSettings.load();
      final documents = await getApplicationDocumentsDirectory();
      final log = ClientLog(File(p.join(documents.path, 'client_log.csv')));

      final items = <TransferItem>[];
      for (final f in widget.files) {
        items.add(await prepareItem(File(f.path), f.name));
        if (!mounted) return;
        setState(() => _prepared++);
      }

      final controller = SyncController(
        fetchManifest: () => _manifest
            .fetch(items.first.requestId)
            .timeout(const Duration(seconds: 15)),
        uploader: LoggingUploader(
          RoutingUploader(
            settings: settings,
            whole: WholeUploader(_api),
            chunked: ChunkedUploader(_api, chunkSize: settings.chunkSize),
          ),
          log: log,
          settings: settings,
          parallel: settings.parallel,
        ),
      );
      setState(() {
        _controller = controller;
        _logFile = log.file;
      });
      final skippedRows = <Future<void>>[];
      await controller.run(items, parallel: settings.parallel,
          onOutcome: (item, outcome) {
        // Skipped before anything was sent, so no uploader logged it.
        if (controller.phase == SyncPhase.checking) {
          skippedRows.add(log.addSkipped(item,
              settings: settings, parallel: settings.parallel));
        }
        _showResult(item, outcome);
      });
      await Future.wait(skippedRows);
    } on Object catch (e) {
      _error = 'Could not send the files: $e';
    }
    if (mounted) setState(() => _finished = true);
  }

  void _showResult(TransferItem item, TransferOutcome outcome) {
    if (!mounted) return;
    final text = switch (outcome.result) {
      TransferResult.ok => 'Arrived and verified',
      TransferResult.duplicate => 'Skipped, already on the computer',
      TransferResult.hashMismatch => 'Damaged on the way, not stored',
      TransferResult.failed => 'Failed. ${outcome.message ?? ''}',
    };
    final retries =
        outcome.retries == 0 ? '' : ' (reconnected ${outcome.retries}×)';
    setState(() => _results.add('${item.name}: $text$retries'));
  }

  Future<void> _copyLog() async {
    final file = _logFile;
    if (file == null || !await file.exists()) return;
    await Clipboard.setData(ClipboardData(text: await file.readAsString()));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Phone log copied')));
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    // Leaving would close the connection, so the way back opens at the end.
    return PopScope(
      canPop: _finished,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Sending'),
          automaticallyImplyLeading: _finished,
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              if (_error != null)
                Text(_error!)
              else if (controller == null) ...[
                Text('Reading file $_prepared of ${widget.files.length}…'),
                const SizedBox(height: 12),
                const LinearProgressIndicator(),
              ] else
                SyncProgressView(controller: controller),
              const SizedBox(height: 20),
              for (final line in _results)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(line),
                ),
              if (_finished && _logFile != null) ...[
                const SizedBox(height: 12),
                OutlinedButton(
                  onPressed: _copyLog,
                  child: const Text('Copy phone log (CSV)'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
