// Copyright 2013 The Flutter Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// ignore_for_file: public_member_api_docs

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import 'transfer_settings_sheet.dart';

class PbColors {
  static const primary = Color(0xFF2459E0);
  static const background = Color(0xFFF5F7FA);
  static const surface = Color(0xFFFFFFFF);
  static const text = Color(0xFF14181F);
  static const muted = Color(0xFF5A6372);
  static const border = Color(0xFFE2E6EC);
  static const tint = Color(0xFFE9EFFC);
  static const tile = Color(0xFFD9DEE6);
  static const success = Color(0xFF1F7A3F);
  static const successBg = Color(0xFFE7F5EC);
}

class ImagePickerPage extends StatefulWidget {
  const ImagePickerPage({super.key, this.connectedTo, this.onSend});

  /// Name of the paired desktop client
  final String? connectedTo;

  /// Called with the picked files when "Send to computer" is tapped.
  final ValueChanged<List<XFile>>? onSend;

  @override
  State<ImagePickerPage> createState() => _ImagePickerPageState();
}

class _ImagePickerPageState extends State<ImagePickerPage> {
  static const _columns = 5;
  static const _maxTiles = 15;
  static const _videoExtensions = {
    'mp4', 'mov', 'm4v', '3gp', 'webm', 'mkv', 'avi', 'hevc',
  };

  final ImagePicker _picker = ImagePicker();
  List<XFile> _files = <XFile>[];
  int? _totalBytes;
  String? _error;
  bool _picking = false;

  @override
  void initState() {
    super.initState();
  }

  Future<void> _pick({required bool append}) async {
    if (_picking) return;
    setState(() => _picking = true);
    try {
      final picked = await _pickMedia();
      if (!mounted) return;
      if (picked.isEmpty) {
        setState(() => _picking = false);
        return;
      }
      final next = append ? _merge(_files, picked) : picked;
      setState(() {
        _files = next;
        _error = null;
        _picking = false;
      });
      _updateTotalSize();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Could not open the photo picker: $e';
        _picking = false;
      });
    }
  }

  /// image_picker saves photos again as new files on iOS and gives every file a
  /// random name. file_picker copies the file as it is and keeps its name.
  Future<List<XFile>> _pickMedia() async {
    if (defaultTargetPlatform != TargetPlatform.iOS) {
      return _picker.pickMultipleMedia();
    }
    final picked = await FilePicker.pickFiles(
      type: FileType.media,
      darwinOptions: const DarwinOptions(
        // The original format, for example HEIC, instead of a converted JPEG.
        assetRepresentationMode: DarwinAssetRepresentationMode.current,
        orderedSelection: false, // keeps swiping over several photos possible
      ),
    );
    return [for (final f in picked) f.xFile];
  }

  List<XFile> _merge(List<XFile> current, List<XFile> added) {
    final seen = current.map((f) => f.path).toSet();
    return [...current, ...added.where((f) => seen.add(f.path))];
  }

  Future<void> _updateTotalSize() async {
    final files = _files;
    setState(() => _totalBytes = null);
    var total = 0;
    for (final f in files) {
      try {
        total += await f.length();
      } catch (_) {
        // Failed to calculate size, left out of total.
      }
    }
    if (!mounted || !identical(files, _files)) return;
    setState(() => _totalBytes = total);
  }

  void _remove(XFile file) {
    setState(() => _files = _files.where((f) => f != file).toList());
    _updateTotalSize();
  }

  void _send() {
    if (_files.isEmpty) return;
    final onSend = widget.onSend;
    if (onSend != null) {
      onSend(List.unmodifiable(_files));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Sending is not connected yet.')),
      );
    }
  }

  bool _isVideo(XFile f) {
    final mime = f.mimeType;
    if (mime != null) return mime.startsWith('video/');
    final name = f.name.isNotEmpty ? f.name : f.path;
    final dot = name.lastIndexOf('.');
    if (dot < 0) return false;
    return _videoExtensions.contains(name.substring(dot + 1).toLowerCase());
  }

  static String _formatBytes(int bytes) {
    const units = ['B', 'KB', 'MB', 'GB'];
    var value = bytes.toDouble();
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    final digits = unit == 0 || value >= 10 ? 0 : 1;
    return '${value.toStringAsFixed(digits)} ${units[unit]}';
  }

  String _summary() {
    final videos = _files.where(_isVideo).length;
    final photos = _files.length - videos;
    final parts = <String>[
      _totalBytes == null ? 'Calculating size…' : _formatBytes(_totalBytes!),
      if (photos > 0) '$photos photo${photos == 1 ? '' : 's'}',
      if (videos > 0) '$videos video${videos == 1 ? '' : 's'}',
    ];
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: PbColors.background,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _Header(
              connectedTo: widget.connectedTo,
              onSettings: () => showTransferSettings(context),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Photos to send',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                        color: PbColors.text,
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      "Chosen with your phone's photo picker.",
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
                    _files.isEmpty ? _emptyCard() : _pickedCard(),
                    if (_files.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      _addMoreButton(),
                    ],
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

  Widget _card({required Widget child}) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: PbColors.surface,
          border: Border.all(color: PbColors.border),
          borderRadius: BorderRadius.circular(12),
        ),
        child: child,
      );

  Widget _emptyCard() {
    return _card(
      child: Column(
        children: [
          const SizedBox(height: 12),
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: PbColors.tint,
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Icon(Icons.photo_library_outlined,
                color: PbColors.primary, size: 28),
          ),
          const SizedBox(height: 12),
          const Text(
            'No photos picked yet',
            style: TextStyle(
                fontSize: 17, fontWeight: FontWeight.w600, color: PbColors.text),
          ),
          const SizedBox(height: 4),
          const Text(
            'Choose photos and videos to send to your computer.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: PbColors.muted),
          ),
          const SizedBox(height: 16),
          SizedBox(
            height: 48,
            child: FilledButton.icon(
              onPressed: _picking ? null : () => _pick(append: false),
              style: _primaryStyle,
              icon: const Icon(Icons.add_photo_alternate_outlined, size: 20),
              label: const Text('Choose photos'),
            ),
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }

  Widget _pickedCard() {
    final overflow = _files.length > _maxTiles;
    final shown = overflow ? _files.take(_maxTiles - 1).toList() : _files;
    final extra = _files.length - shown.length;

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${_files.length} picked',
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: PbColors.text,
                  ),
                ),
              ),
              TextButton(
                onPressed: _picking ? null : () => _pick(append: false),
                style: TextButton.styleFrom(
                  foregroundColor: PbColors.primary,
                  minimumSize: const Size(44, 44),
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  textStyle: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w600),
                ),
                child: const Text('Change'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          GridView.count(
            crossAxisCount: _columns,
            mainAxisSpacing: 6,
            crossAxisSpacing: 6,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            children: [
              for (final f in shown)
                _Thumbnail(
                  key: ValueKey(f.path),
                  file: f,
                  isVideo: _isVideo(f),
                  onRemove: () => _remove(f),
                ),
              if (extra > 0)
                Container(
                  decoration: BoxDecoration(
                    color: PbColors.tint,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    '+$extra',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: PbColors.primary,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          const Text(
            'Long-press a photo to remove it.',
            style: TextStyle(fontSize: 13, color: PbColors.muted),
          ),
        ],
      ),
    );
  }

  Widget _addMoreButton() {
    return SizedBox(
      height: 48,
      child: OutlinedButton.icon(
        onPressed: _picking ? null : () => _pick(append: true),
        style: OutlinedButton.styleFrom(
          foregroundColor: PbColors.text,
          backgroundColor: PbColors.surface,
          side: const BorderSide(color: PbColors.border),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          textStyle:
              const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
        icon: const Icon(Icons.add, size: 18),
        label: const Text('Add more photos'),
      ),
    );
  }

  Widget _footer() {
    final hasFiles = _files.isNotEmpty;
    return Container(
      padding: EdgeInsets.fromLTRB(
          20, 14, 20, 14 + MediaQuery.paddingOf(context).bottom),
      decoration: const BoxDecoration(
        color: PbColors.surface,
        border: Border(top: BorderSide(color: PbColors.border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  hasFiles ? '${_files.length} selected' : 'Nothing selected',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: PbColors.text,
                  ),
                ),
                if (hasFiles)
                  Text(
                    _summary(),
                    style:
                        const TextStyle(fontSize: 13, color: PbColors.muted),
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            height: 48,
            child: FilledButton(
              onPressed: hasFiles ? _send : null,
              style: _primaryStyle,
              child: const Text('Send to computer'),
            ),
          ),
        ],
      ),
    );
  }

  static final ButtonStyle _primaryStyle = FilledButton.styleFrom(
    backgroundColor: PbColors.primary,
    foregroundColor: Colors.white,
    disabledBackgroundColor: PbColors.border,
    disabledForegroundColor: PbColors.muted,
    padding: const EdgeInsets.symmetric(horizontal: 20),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
  );
}

class _Header extends StatelessWidget {
  const _Header({required this.connectedTo, required this.onSettings});

  final String? connectedTo;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final connected = connectedTo != null;
    return Container(
      height: 64,
      padding: const EdgeInsets.only(left: 20, right: 8),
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
            child: const Icon(Icons.arrow_forward, color: Colors.white, size: 18),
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
              color: connected ? PbColors.successBg : PbColors.border,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: connected ? PbColors.success : PbColors.muted,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  connectedTo ?? 'Not connected',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: connected ? PbColors.success : PbColors.muted,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: onSettings,
            tooltip: 'Transfer settings',
            icon: const Icon(Icons.settings_outlined, color: PbColors.muted),
          ),
        ],
      ),
    );
  }
}

class _Thumbnail extends StatelessWidget {
  const _Thumbnail({
    super.key,
    required this.file,
    required this.isVideo,
    required this.onRemove,
  });

  final XFile file;
  final bool isVideo;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final Widget content = isVideo
        ? Container(
            color: const Color(0xFF2B3240),
            alignment: Alignment.center,
            child: const Icon(Icons.play_circle_outline,
                color: Colors.white, size: 22),
          )
        : Image(
            image: kIsWeb
                ? NetworkImage(file.path) as ImageProvider
                : ResizeImage(FileImage(File(file.path)), width: 200),
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => Container(
              color: PbColors.tile,
              alignment: Alignment.center,
              child: const Icon(Icons.image_not_supported_outlined,
                  color: PbColors.muted, size: 18),
            ),
          );

    return Semantics(
      label: '${isVideo ? 'Video' : 'Photo'} ${file.name}',
      hint: 'Long-press to remove',
      child: GestureDetector(
        onLongPress: onRemove,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: ColoredBox(color: PbColors.tile, child: content),
        ),
      ),
    );
  }
}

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
          const Icon(Icons.error_outline, color: Color(0xFFB42318), size: 20),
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
