import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'cloud_queue.dart';
import 'google_sign_in.dart';

/// The Google account, the switch for sending, and what still has to be sent.
class GoogleAccountPanel extends StatefulWidget {
  const GoogleAccountPanel({
    super.key,
    required this.account,
    required this.sending,
    required this.onSendingChanged,
    required this.items,
    required this.onRetryFailed,
  });

  final GoogleSignIn account;
  final bool sending;

  /// Null while the server runs, so that a run never changes halfway.
  final ValueChanged<bool>? onSendingChanged;
  final List<CloudItem> items;
  final VoidCallback onRetryFailed;

  @override
  State<GoogleAccountPanel> createState() => _GoogleAccountPanelState();
}

class _GoogleAccountPanelState extends State<GoogleAccountPanel> {
  String? _error;

  Future<void> _try(Future<void> Function() action) async {
    setState(() => _error = null);
    try {
      await action();
    } on GoogleSignInException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on IOException {
      if (mounted) {
        setState(() => _error = 'The sign-in could not be saved or removed.');
      }
    }
  }

  Future<void> _chooseClientFile() async {
    final picked = await FilePicker.pickFile(
      dialogTitle: 'Choose the OAuth client file from Google Cloud',
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    final path = picked?.path;
    if (path != null) await widget.account.useClientFile(File(path));
  }

  @override
  Widget build(BuildContext context) {
    final account = widget.account;
    final failed = widget.items.where((i) => i.failed).length;
    final waiting = widget.items.length - failed;
    final problem = widget.items.map((i) => i.error).nonNulls.firstOrNull;
    return ListenableBuilder(
      listenable: account,
      builder: (context, _) {
        final status = account.status;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Google Photos',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: Color(0xFF14181F),
              ),
            ),
            const SizedBox(height: 8),
            Text(switch (status) {
              GoogleSignInStatus.noClient =>
                'Choose the OAuth client file from Google Cloud first.',
              GoogleSignInStatus.signedOut => 'Not signed in.',
              GoogleSignInStatus.waiting =>
                'Finish the sign-in in your browser.',
              GoogleSignInStatus.signedIn => 'Signed in.',
              GoogleSignInStatus.expired =>
                'The sign-in has expired. Sign in again.',
            }),
            if (_error case final error?) ...[
              const SizedBox(height: 8),
              Text(error, style: const TextStyle(color: Color(0xFFB83232))),
            ],
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: switch (status) {
                GoogleSignInStatus.noClient => [
                    FilledButton(
                      onPressed: () => _try(_chooseClientFile),
                      child: const Text('Choose client file'),
                    ),
                  ],
                GoogleSignInStatus.signedOut ||
                GoogleSignInStatus.expired =>
                  [
                    FilledButton(
                      onPressed: () => _try(account.signIn),
                      child: const Text('Sign in to Google'),
                    ),
                    OutlinedButton(
                      onPressed: () => _try(_chooseClientFile),
                      child: const Text('Change client file'),
                    ),
                  ],
                GoogleSignInStatus.waiting => [
                    OutlinedButton(
                      onPressed: account.cancel,
                      child: const Text('Cancel'),
                    ),
                  ],
                GoogleSignInStatus.signedIn => [
                    OutlinedButton(
                      onPressed: () => _try(account.signOut),
                      child: const Text('Sign out'),
                    ),
                  ],
              },
            ),
            const SizedBox(height: 10),
            Material(
              type: MaterialType.transparency, // the card would hide taps
              child: SwitchListTile(
                key: const Key('send_to_google'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Send new photos to Google Photos'),
                subtitle: Text(widget.onSendingChanged == null
                    ? 'Stop the server to change this.'
                    : 'Only photos received while this is on are sent. '
                        'Keep it off during experiment runs.'),
                value: widget.sending,
                onChanged: widget.onSendingChanged,
              ),
            ),
            if (widget.items.isNotEmpty) ...[
              Text('$waiting waiting, $failed failed'),
              if (problem != null)
                Text(problem, style: const TextStyle(color: Color(0xFFB83232))),
              if (failed > 0)
                TextButton(
                  onPressed: widget.onRetryFailed,
                  child: const Text('Try failed photos again'),
                ),
            ],
          ],
        );
      },
    );
  }
}
