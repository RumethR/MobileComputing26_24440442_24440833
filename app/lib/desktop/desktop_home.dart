import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'edge_server.dart';

class DesktopHome extends StatefulWidget {
  const DesktopHome({super.key});
  @override
  State<DesktopHome> createState() => _DesktopHomeState();
}

class _DesktopHomeState extends State<DesktopHome> {
  EdgeServer? _server;
  List<String> _addresses = [];
  String _status = 'Stopped';

  Future<void> _toggle() async {
    if (_server?.running == true) {
      await _server!.stop();
      setState(() => _status = 'Stopped');
      return;
    }
    final docs = await getApplicationDocumentsDirectory();
    final base = p.join(docs.path, 'photo_bridge');
    _server = EdgeServer(
      storageDir: p.join(base, 'storage'),
      resultsDir: p.join(base, 'results'),
    );
    await _server!.start();
    final ifaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
    setState(() {
      _addresses = [for (final i in ifaces) for (final a in i.addresses) a.address];
      _status = 'Running. Saving to $base';
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Edge node')),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_status),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _toggle,
            child: Text(_server?.running == true ? 'Stop' : 'Start'),
          ),
          const SizedBox(height: 24),
          const Text('Phone should upload to:'),
          for (final a in _addresses) SelectableText('http://$a:5000'),
        ]),
      ),
    );
  }
}