
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cloud/cloud_queue.dart';
import 'cloud/google_account_panel.dart';
import 'cloud/google_photos_uploader.dart';
import 'cloud/google_sign_in.dart';
import 'edge_server.dart';
import 'pairing_code.dart';

class DesktopHome extends StatefulWidget {
  const DesktopHome({super.key});

  @override
  State<DesktopHome> createState() => _DesktopHomeState();
}

class _DesktopHomeState extends State<DesktopHome> {
  static const _prefKey = 'base_dir';
  static const _codeKey = 'pairing_code';
  static const _googleKey = 'send_to_google_photos';

  static const Color primaryBlue = Color(0xFF2459E0);
  static const Color backgroundColor = Color(0xFFF5F7FA);
  static const Color borderColor = Color(0xFFE2E6EC);
  static const Color secondaryText = Color(0xFF647084);

  EdgeServer? _server;
  String? _baseDir;
  String? _pairingCode;
  GoogleSignIn? _google;
  bool _sendToGoogle = false;
  CloudQueue? _queue; // made with the server, but only started if switched on
  GooglePhotosUploader? _uploader;

  List<String> _addresses = [];
  String _status = 'Stopped';

  /// Server and queue are ending. Until both have, nothing new may start.
  bool _stopping = false;

  bool get _running => _stopping || _server?.running == true;

  bool get _hasError => _status.startsWith('Could not start:');

  @override
  void initState() {
    super.initState();
    _loadFolder();
    _loadGoogle();
  }

  @override
  void dispose() {
    _server?.stop();
    _stopQueue();
    _google?.dispose();
    super.dispose();
  }

  Future<void> _loadFolder() async {
    final prefs = await SharedPreferences.getInstance();

    var dir = prefs.getString(_prefKey);

    if (dir == null) {
      final docs = await getApplicationDocumentsDirectory();
      dir = p.join(docs.path, 'photo_bridge');
    }

    // Kept between launches, so the phone only has to be paired once.
    var code = prefs.getString(_codeKey);
    if (code == null) {
      code = newPairingCode();
      await prefs.setString(_codeKey, code);
    }

    if (mounted) {
      setState(() {
        _baseDir = dir;
        _pairingCode = code;
        _sendToGoogle = prefs.getBool(_googleKey) ?? false;
      });
    }
  }

  Future<void> _loadGoogle() async {
    final support = await getApplicationSupportDirectory();
    final google =
        GoogleSignIn(directory: Directory(p.join(support.path, 'google')));
    await google.load();
    if (!mounted) return google.dispose();
    google.addListener(() {
      // Files that waited for the sign-in may go now.
      if (google.status == GoogleSignInStatus.signedIn) _queue?.retryNow();
    });
    setState(() => _google = google);
  }

  Future<void> _setSendToGoogle(bool on) async {
    setState(() => _sendToGoogle = on);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_googleKey, on);
  }

  /// The list lies next to the storage folder, because it names files in there.
  Future<void> _openQueue(String base) async {
    final uploader = _uploader = GooglePhotosUploader(
      accessToken: () async =>
          await _google?.accessToken() ??
          (throw const CloudUploadException.temporary('Not ready yet')),
    );
    final queue = _queue = CloudQueue(
      storageDir: Directory(p.join(base, 'storage')),
      stateFile: File(p.join(base, 'google_photos_queue.json')),
      uploader: uploader,
      onChanged: () {
        if (mounted) setState(() {});
      },
    );
    if (_sendToGoogle) await queue.start();
  }

  /// Breaks off an upload in progress. The file stays listed and is sent again
  /// after the next start.
  Future<void> _stopQueue() async {
    final stopped = _queue?.stop(); // before close, so no other file is begun
    _uploader?.close();
    await stopped;
  }

  Future<void> _chooseFolder() async {
    final picked = await FilePicker.getDirectoryPath(
      dialogTitle: 'Choose where photos and logs are saved',
    );

    if (picked == null) return;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefKey, picked);

    if (mounted) {
      setState(() => _baseDir = picked);
    }
  }

  Future<void> _toggle() async {
    if (_running) {
      setState(() => _stopping = true);
      try {
        await _server!.stop();
        await _stopQueue();
      } finally {
        _stopping = false;
        if (mounted) setState(() => _status = 'Stopped');
      }
      return;
    }

    final base = _baseDir;
    if (base == null) return;

    try {
      await _openQueue(base);
      _server = EdgeServer(
        storageDir: p.join(base, 'storage'),
        resultsDir: p.join(base, 'results'),
        pairingToken: _pairingCode,
        // Not saving the list must not disturb receiving, so errors are ignored.
        onStored: _sendToGoogle ? (file) => _queue!.add(file).ignore() : null,
      );

      await _server!.start();

      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      );

      if (!mounted) return;

      setState(() {
        _addresses = [
          for (final i in ifaces)
            for (final a in i.addresses)
              a.address
        ];
        _status = 'Running';
      });
    } catch (e) {
      await _stopQueue();
      if (!mounted) return;

      setState(() {
        _server = null;
        _status = 'Could not start: $e';
      });
    }
  }

  Future<void> _clearStorage() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete all received photos?'),
        content: const Text(
          'This deletes the photos the phone sent and all unfinished uploads '
          'from this computer. It cannot be undone. The logs are kept. Photos '
          'that still wait for Google Photos are not sent.\n\n'
          'Make sure that no phone is sending.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (sure != true) return;

    String message;
    try {
      await _stopQueue(); // Windows cannot delete a file that is being read
      final deleted = await _server!.clearStorage();
      await _queue!.clear(); // file names are used again from here
      message = 'Deleted $deleted photos';
    } catch (e) {
      message = 'Could not delete everything: $e';
    }
    try {
      if (_running) await _openQueue(_baseDir!);
    } catch (e) {
      message = '$message. Sending to Google Photos stopped: $e';
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final base = _baseDir;

    final statusColor = _running
        ? const Color(0xFF16A36A)
        : _hasError
            ? const Color(0xFFDC4545)
            : secondaryText;

    return Scaffold(
      backgroundColor: backgroundColor,

      appBar: AppBar(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        elevation: 0,
        toolbarHeight: 68,
        titleSpacing: 28,
        title: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: primaryBlue,
                borderRadius: BorderRadius.circular(9),
              ),
              child: const Icon(
                Icons.lan_rounded,
                color: Colors.white,
                size: 21,
              ),
            ),
            const SizedBox(width: 12),
            const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Photo Bridge',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF14181F),
                  ),
                ),
                Text(
                  'Edge Node',
                  style: TextStyle(
                    fontSize: 12,
                    color: secondaryText,
                    fontWeight: FontWeight.w400,
                  ),
                ),
              ],
            ),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 28),
            child: _StatusBadge(
              label: _running
                  ? 'Running'
                  : _hasError
                      ? 'Error'
                      : 'Stopped',
              color: statusColor,
            ),
          ),
        ],
      ),

      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(
          horizontal: 24,
          vertical: 40,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Main heading
                const Text(
                  'Edge Node',
                  style: TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF14181F),
                  ),
                ),

                const SizedBox(height: 7),

                const Text(
                  'Manage your photo transfer server and storage settings.',
                  style: TextStyle(
                    fontSize: 14,
                    color: secondaryText,
                    height: 1.5,
                  ),
                ),

                const SizedBox(height: 28),

                // Main status card
                _SectionCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Server status',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF14181F),
                        ),
                      ),

                      const SizedBox(height: 20),

                      Row(
                        children: [
                          Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(
                              color: statusColor.withValues(alpha: 0.10),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Icon(
                              _running
                                  ? Icons.check_circle_outline_rounded
                                  : _hasError
                                      ? Icons.error_outline_rounded
                                      : Icons.power_settings_new_rounded,
                              color: statusColor,
                              size: 25,
                            ),
                          ),

                          const SizedBox(width: 14),

                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _running
                                      ? 'Server is running'
                                      : _hasError
                                          ? 'Unable to start server'
                                          : 'Server is stopped',
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: Color(0xFF14181F),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  _running
                                      ? 'Ready to receive photos from your phone.'
                                      : _hasError
                                          ? 'Check the error details below.'
                                          : 'Start the server to begin receiving photos.',
                                  style: const TextStyle(
                                    fontSize: 13,
                                    color: secondaryText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),

                      if (_hasError) ...[
                        const SizedBox(height: 16),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFFF0F0),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: SelectableText(
                            _status,
                            style: const TextStyle(
                              fontSize: 12,
                              color: Color(0xFFB83232),
                            ),
                          ),
                        ),
                      ],

                      const SizedBox(height: 22),

                      SizedBox(
                        width: double.infinity,
                        height: 46,
                        child: FilledButton.icon(
                          onPressed: base == null || _stopping ? null : _toggle,
                          style: FilledButton.styleFrom(
                            backgroundColor: _running
                                ? const Color(0xFFDC4545)
                                : primaryBlue,
                            foregroundColor: Colors.white,
                            disabledBackgroundColor: Colors.grey.shade300,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(9),
                            ),
                            elevation: 0,
                          ),
                          icon: Icon(
                            _running
                                ? Icons.stop_rounded
                                : Icons.play_arrow_rounded,
                          ),
                          label: Text(
                            _running ? 'Stop Edge Node' : 'Start Edge Node',
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 20),

                // Upload addresses
                if (_running && _addresses.isNotEmpty) ...[
                  _SectionCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Row(
                          children: [
                            Icon(
                              Icons.wifi_rounded,
                              color: primaryBlue,
                              size: 21,
                            ),
                            SizedBox(width: 9),
                            Text(
                              'Phone connection',
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF14181F),
                              ),
                            ),
                          ],
                        ),

                        const SizedBox(height: 8),

                        const Text(
                          'Use one of the following addresses to upload photos from your phone.',
                          style: TextStyle(
                            fontSize: 13,
                            color: secondaryText,
                            height: 1.5,
                          ),
                        ),

                        const SizedBox(height: 18),

                        Row(
                          children: [
                            const Text(
                              'Pairing code',
                              style: TextStyle(
                                fontSize: 13,
                                color: secondaryText,
                              ),
                            ),
                            const SizedBox(width: 12),
                            SelectableText(
                              _pairingCode ?? '',
                              style: const TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 4,
                                color: Color(0xFF14181F),
                              ),
                            ),
                          ],
                        ),

                        const SizedBox(height: 14),

                        for (final address in _addresses)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 13,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFE9EFFC),
                                borderRadius: BorderRadius.circular(9),
                              ),
                              child: SelectableText(
                                'http://$address:5000',
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: primaryBlue,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                ],

                if (_google case final google?) ...[
                  _SectionCard(child: GoogleAccountPanel(
                    account: google,
                    items: _queue?.items ?? const [],
                    onRetryFailed: () => _queue?.retryFailed(),
                  )),
                  const SizedBox(height: 20),
                ],

                // Storage settings
                _SectionCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(
                            Icons.folder_outlined,
                            color: primaryBlue,
                            size: 21,
                          ),
                          SizedBox(width: 9),
                          Text(
                            'Storage location',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF14181F),
                            ),
                          ),
                        ],
                      ),

                      const SizedBox(height: 8),

                      const Text(
                        'Choose where received photos and server logs are saved.',
                        style: TextStyle(
                          fontSize: 13,
                          color: secondaryText,
                          height: 1.5,
                        ),
                      ),

                      const SizedBox(height: 18),

                      // Main directory
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF5F7FA),
                          borderRadius: BorderRadius.circular(9),
                          border: Border.all(color: borderColor),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'SAVE DIRECTORY',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.8,
                                color: secondaryText,
                              ),
                            ),

                            const SizedBox(height: 8),

                            SelectableText(
                              base ?? 'Loading...',
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                                color: Color(0xFF14181F),
                                height: 1.5,
                              ),
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 14),

                      _FolderRow(
                        icon: Icons.photo_library_outlined,
                        title: 'Photos',
                        path: base == null
                            ? 'Loading...'
                            : p.join(base, 'storage'),
                      ),

                      const Divider(
                        height: 22,
                        color: borderColor,
                      ),

                      _FolderRow(
                        icon: Icons.description_outlined,
                        title: 'Logs',
                        path: base == null
                            ? 'Loading...'
                            : p.join(base, 'results'),
                      ),

                      const SizedBox(height: 20),

                      SizedBox(
                        width: double.infinity,
                        height: 43,
                        child: OutlinedButton.icon(
                          onPressed: base == null || _running
                              ? null
                              : _chooseFolder,
                          style: OutlinedButton.styleFrom(
                            foregroundColor: primaryBlue,
                            side: const BorderSide(color: borderColor),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(9),
                            ),
                          ),
                          icon: const Icon(
                            Icons.drive_file_move_outline,
                            size: 18,
                          ),
                          label: const Text(
                            'Change storage folder',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),

                      const SizedBox(height: 10),

                      Material(
                        type: MaterialType.transparency, // the card would hide taps
                        child: SwitchListTile(
                          key: const Key('send_to_google'),
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Sync new media to Google Photos'),
                          subtitle: Text(_running
                              ? 'Stop the server to change this.'
                              : 'Only photos received while this is on are sent.'),
                          value: _sendToGoogle,
                          // Locked while running, so a run never changes halfway.
                          onChanged: base == null || _running
                              ? null
                              : _setSendToGoogle,
                        ),
                      ),

                      const SizedBox(height: 10),

                      SizedBox(
                        width: double.infinity,
                        height: 43,
                        child: OutlinedButton.icon(
                          onPressed: _running && !_stopping ? _clearStorage : null,
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFFDC4545),
                            side: const BorderSide(color: borderColor),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(9),
                            ),
                          ),
                          icon: const Icon(Icons.delete_outline, size: 18),
                          label: const Text(
                            'Delete received photos',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),

                      if (_running) ...[
                        const SizedBox(height: 10),
                        const Row(
                          children: [
                            Icon(
                              Icons.info_outline,
                              size: 14,
                              color: secondaryText,
                            ),
                            SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                'Stop the server before changing the storage folder.',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: secondaryText,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),

                const SizedBox(height: 28),

                // Footer
                const Center(
                  child: Text(
                    'Photo Bridge Desktop  •  Edge Node',
                    style: TextStyle(
                      fontSize: 11,
                      color: Color(0xFF929BA9),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// --------------------------------------------------
// Reusable section card
// --------------------------------------------------

class _SectionCard extends StatelessWidget {
  final Widget child;

  const _SectionCard({required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: const Color(0xFFE2E6EC),
        ),
      ),
      child: child,
    );
  }
}

// --------------------------------------------------
// Status badge
// --------------------------------------------------

class _StatusBadge extends StatelessWidget {
  final String label;
  final Color color;

  const _StatusBadge({
    required this.label,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: 12,
        vertical: 7,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(30),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 7),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

// --------------------------------------------------
// Folder row
// --------------------------------------------------

class _FolderRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String path;

  const _FolderRow({
    required this.icon,
    required this.title,
    required this.path,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          icon,
          color: const Color(0xFF647084),
          size: 20,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF14181F),
                ),
              ),
              const SizedBox(height: 4),
              SelectableText(
                path,
                style: const TextStyle(
                  fontSize: 12,
                  color: Color(0xFF647084),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
