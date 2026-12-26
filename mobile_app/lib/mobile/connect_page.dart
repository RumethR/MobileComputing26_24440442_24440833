import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/protocol.dart';
import 'image_picker.dart';
import 'send_page.dart';
import 'transfer/prepare.dart';
import 'transfer/transfer_types.dart';
import 'transfer/upload_api.dart';

/// First screen: where the computer is and which pairing code it shows.
class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key});

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  static const _hostKey = 'edge_host';
  static const _portKey = 'edge_port';
  static const _codeKey = 'edge_code';

  final _form = GlobalKey<FormState>();
  final _host = TextEditingController();
  final _port = TextEditingController(text: '${Protocol.defaultPort}');
  final _code = TextEditingController();
  bool _connecting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadLast();
  }

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _loadLast() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    _host.text = prefs.getString(_hostKey) ?? '';
    _port.text = prefs.getString(_portKey) ?? _port.text;
    _code.text = prefs.getString(_codeKey) ?? '';
  }

  Future<void> _connect() async {
    if (_connecting || !_form.currentState!.validate()) return;
    setState(() {
      _connecting = true;
      _error = null;
    });

    final host = _host.text.trim();
    final connection = EdgeConnection(
      baseUri:
          Uri(scheme: 'http', host: host, port: int.parse(_port.text.trim())),
      pairingToken: _code.text.trim(),
    );
    final api = UploadApi(connection);
    String? error;
    try {
      await api.checkConnection(newRequestId());
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_hostKey, host);
      await prefs.setString(_portKey, _port.text.trim());
      await prefs.setString(_codeKey, _code.text.trim());
    } on Exception catch (e) {
      error = describeError(e);
    } finally {
      api.close();
    }

    if (!mounted) return;
    setState(() {
      _connecting = false;
      _error = error;
    });
    if (error != null) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (context) => ImagePickerPage(
        connectedTo: host,
        onSend: (files) => Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => SendPage(connection: connection, files: files),
        )),
      ),
    ));
  }

  String? _checkHost(String? value) {
    final host = (value ?? '').trim();
    if (host.isEmpty) return 'Enter the address shown on the computer';
    if (host.contains(RegExp(r'[\s/:]'))) {
      return 'Only the address, for example 192.168.1.20';
    }
    return null;
  }

  String? _checkPort(String? value) {
    final port = int.tryParse((value ?? '').trim());
    return port == null || port < 1 || port > 65535 ? 'Invalid port' : null;
  }

  String? _checkCode(String? value) =>
      RegExp(r'^\d{6}$').hasMatch((value ?? '').trim())
          ? null
          : 'Enter the 6 digits shown on the computer';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Connect to your computer')),
      body: SafeArea(
        child: Form(
          key: _form,
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              const Text(
                'Start the server in Photo Bridge on your computer, then copy '
                'the address and pairing code from its screen.',
                style: TextStyle(color: PbColors.muted, height: 1.45),
              ),
              const SizedBox(height: 20),
              TextFormField(
                controller: _host,
                validator: _checkHost,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: const InputDecoration(
                    labelText: 'IP address', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: _port,
                validator: _checkPort,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                    labelText: 'Port', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: _code,
                validator: _checkCode,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                    labelText: 'Pairing code', border: OutlineInputBorder()),
              ),
              if (_error != null) ...[
                const SizedBox(height: 14),
                Text(_error!, style: const TextStyle(color: Color(0xFFB42318))),
              ],
              const SizedBox(height: 20),
              FilledButton(
                onPressed: _connecting ? null : _connect,
                child: Text(_connecting ? 'Connecting…' : 'Connect'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
