import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/protocol.dart';
import 'image_picker.dart';
import 'send_page.dart';
import 'transfer/edge_tls.dart';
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
  static const _tlsKey = 'edge_tls';
  static const _fingerprintKey = 'edge_fingerprint';

  final _form = GlobalKey<FormState>();
  final _host = TextEditingController();
  final _port = TextEditingController(text: '${Protocol.defaultPort}');
  final _code = TextEditingController();
  bool _useTls = false;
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
    setState(() => _useTls = prefs.getBool(_tlsKey) ?? false);
  }

  Future<void> _connect() async {
    if (_connecting || !_form.currentState!.validate()) return;
    setState(() {
      _connecting = true;
      _error = null;
    });

    final host = _host.text.trim();
    final port = int.parse(_port.text.trim());
    final useTls = _useTls;
    late final EdgeConnection connection;
    UploadApi? api;
    String? error;
    try {
      String? fingerprint;
      if (useTls) {
        fingerprint = await _trustedFingerprint(host, port);
        if (!mounted) return;
        if (fingerprint == null) {
          setState(() {
            _connecting = false;
            _error = 'Not connected, because the certificate was not trusted.';
          });
          return;
        }
      }
      connection = EdgeConnection(
        baseUri: Uri(scheme: useTls ? 'https' : 'http', host: host, port: port),
        pairingToken: _code.text.trim(),
        fingerprint: fingerprint,
      );
      api = UploadApi(connection);
      await api.checkConnection(newRequestId());
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_tlsKey, useTls);
      await prefs.setString(_hostKey, host);
      await prefs.setString(_portKey, _port.text.trim());
      await prefs.setString(_codeKey, _code.text.trim());
    } on Exception catch (e) {
      error = describeError(e);
    } finally {
      api?.close();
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

  /// The fingerprint to accept, or null if the user does not trust it. Asks only
  /// when the certificate is not the one trusted before.
  Future<String?> _trustedFingerprint(String host, int port) async {
    final prefs = await SharedPreferences.getInstance();
    final known = prefs.getString(_fingerprintKey);
    final shown = await readFingerprint(host, port);
    if (shown == known) return shown;
    if (!mounted) return null;

    final trusted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(known == null
            ? 'Is this your computer?'
            : 'The certificate has changed'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(known == null
                ? 'Compare this with the certificate fingerprint on the '
                    'computer. Trust it only if every character is the same.'
                : 'This is not the computer you trusted before, or its '
                    'certificate was made again. Trust it only if this is the '
                    'same as the fingerprint on the computer.'),
            const SizedBox(height: 12),
            Text(
              shown,
              style: const TextStyle(
                fontFamily: 'Menlo',
                fontFamilyFallback: ['monospace'],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('It matches, trust'),
          ),
        ],
      ),
    );
    if (trusted != true) return null;
    await prefs.setString(_fingerprintKey, shown);
    return shown;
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
              const SizedBox(height: 6),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Encrypt transfers (TLS)'),
                subtitle: const Text('Must be the same on the computer.'),
                value: _useTls,
                onChanged: _connecting
                    ? null
                    : (on) => setState(() => _useTls = on),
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
