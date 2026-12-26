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
      backgroundColor: PbColors.background,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            const _Header(),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Connect to your computer',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                        color: PbColors.text,
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Start the server in Photo Bridge on your computer, then '
                      'copy the address and pairing code from its screen.',
                      style: TextStyle(
                        fontSize: 15,
                        height: 1.45,
                        color: PbColors.muted,
                      ),
                    ),
                    const SizedBox(height: 16),
                    if (_error != null) ...[
                      _ErrorBanner(message: _error!),
                      const SizedBox(height: 16),
                    ],
                    _formCard(),
                  ],
                ),
              ),
            ),
            _footer(),
          ],
        ),
      ),
    );
  }

  Widget _formCard() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: PbColors.surface,
        border: Border.all(color: PbColors.border),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Form(
        key: _form,
        child: Column(
          children: [
            TextFormField(
              controller: _host,
              validator: _checkHost,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: _fieldStyle('IP address', Icons.computer_outlined),
            ),
            const SizedBox(height: 14),
            TextFormField(
              controller: _port,
              validator: _checkPort,
              keyboardType: TextInputType.number,
              decoration: _fieldStyle('Port', Icons.lan_outlined),
            ),
            const SizedBox(height: 14),
            TextFormField(
              controller: _code,
              validator: _checkCode,
              keyboardType: TextInputType.number,
              decoration: _fieldStyle('Pairing code', Icons.lock_outline),
            ),
          ],
        ),
      ),
    );
  }

  InputDecoration _fieldStyle(String label, IconData icon) {
    OutlineInputBorder border(Color color, [double width = 1]) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: color, width: width),
        );
    return InputDecoration(
      labelText: label,
      labelStyle: const TextStyle(color: PbColors.muted),
      prefixIcon: Icon(icon, color: PbColors.muted, size: 20),
      filled: true,
      fillColor: PbColors.background,
      enabledBorder: border(PbColors.border),
      focusedBorder: border(PbColors.primary, 2),
      errorBorder: border(_errorColor),
      focusedErrorBorder: border(_errorColor, 2),
      errorStyle: const TextStyle(color: _errorColor),
    );
  }

  Widget _footer() {
    return Container(
      padding: EdgeInsets.fromLTRB(
          20, 14, 20, 14 + MediaQuery.paddingOf(context).bottom),
      decoration: const BoxDecoration(
        color: PbColors.surface,
        border: Border(top: BorderSide(color: PbColors.border)),
      ),
      child: SizedBox(
        width: double.infinity,
        height: 48,
        child: FilledButton(
          onPressed: _connecting ? null : _connect,
          style: FilledButton.styleFrom(
            backgroundColor: PbColors.primary,
            foregroundColor: Colors.white,
            disabledBackgroundColor: PbColors.border,
            disabledForegroundColor: PbColors.muted,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            textStyle:
                const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
          child: Text(_connecting ? 'Connecting…' : 'Connect'),
        ),
      ),
    );
  }
}

const _errorColor = Color(0xFFB42318);

/// Looks like the header of the upload screen, before a computer is connected.
class _Header extends StatelessWidget {
  const _Header();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 64,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: const BoxDecoration(
        color: PbColors.surface,
        border: Border(bottom: BorderSide(color: PbColors.border)),
      ),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: PbColors.primary,
              borderRadius: BorderRadius.circular(8),
            ),
            child:
                const Icon(Icons.arrow_forward, color: Colors.white, size: 18),
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              'Photo Bridge',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: PbColors.text,
              ),
            ),
          ),
          Container(
            height: 28,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: PbColors.border,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: const BoxDecoration(
                    color: PbColors.muted,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
                const Text(
                  'Not connected',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: PbColors.muted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Looks like the error message of the upload screen.
class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFDECEC),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, color: _errorColor, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(fontSize: 14, color: Color(0xFF8A1C12)),
            ),
          ),
        ],
      ),
    );
  }
}
