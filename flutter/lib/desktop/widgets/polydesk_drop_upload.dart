import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../models/file_model.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';

/// PolyDesk (No. 1): files dropped on the session window go to the Desktop
/// of the remote computer.
///
/// Uploads need a file-transfer connection, so one is opened in the
/// background with the session's token (no second sign-in) and closed when
/// the transfer ends.
class PolyDeskDropUpload extends StatefulWidget {
  final String id;
  final FFI ffi;
  final Widget child;
  const PolyDeskDropUpload(
      {Key? key, required this.id, required this.ffi, required this.child})
      : super(key: key);

  @override
  State<PolyDeskDropUpload> createState() => _PolyDeskDropUploadState();
}

class _PolyDeskDropUploadState extends State<PolyDeskDropUpload> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return DropTarget(
      onDragEntered: (_) => setState(() => _hover = true),
      onDragExited: (_) => setState(() => _hover = false),
      onDragDone: (detail) {
        setState(() => _hover = false);
        final paths = detail.files.map((f) => f.path).toList();
        if (paths.isNotEmpty) {
          unawaited(_upload(widget.id, widget.ffi, paths));
        }
      },
      child: Stack(children: [
        widget.child,
        if (_hover)
          Positioned.fill(
            child: IgnorePointer(
              child: Container(
                color: MyTheme.accent.withOpacity(0.25),
                alignment: Alignment.center,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  decoration: BoxDecoration(
                      color: MyTheme.accent,
                      borderRadius: BorderRadius.circular(10)),
                  child: Text(translate('polydesk_drop_to_desktop'),
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w600)),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}

Future<void> _upload(String id, FFI session, List<String> paths) async {
  final ffi = FFI(null);
  // Overwrite questions are shown over the session window.
  ffi.dialogManager.setOverlayState(session.dialogManager.overlayKeyState);
  ffi.start(id,
      isFileTransfer: true,
      connToken: bind.sessionGetConnToken(sessionId: session.sessionId));
  try {
    final remote = ffi.fileModel.remoteController;
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (remote.homePath.isEmpty) {
      if (DateTime.now().isAfter(deadline)) {
        showToast(translate('polydesk_drop_failed'));
        return;
      }
      await Future.delayed(const Duration(milliseconds: 300));
    }
    final isWin = ffi.ffiModel.pi.platform == kPeerPlatformWindows;
    // The peer reports the active user's real Desktop (OneDrive and other
    // redirection included). Without it nothing is written: a guessed path
    // put files in a folder the user never sees.
    final desktop = ffi.ffiModel.pi.platformAdditions['polydesk_desktop'];
    if (desktop is! String || desktop.isEmpty) {
      showToast(translate('polydesk_drop_no_desktop'));
      return;
    }
    final items = SelectedItems(isLocal: true);
    for (final path in paths) {
      final isDir = FileSystemEntity.isDirectorySync(path);
      items.add(Entry()
        ..path = path
        ..name = path.split(Platform.pathSeparator).last
        ..entryType = isDir ? 1 : 4
        ..size = isDir ? 0 : File(path).lengthSync());
    }
    final target = DirectoryData(FileDirectory()..path = desktop,
        DirectoryOptions(home: remote.homePath, isWindows: isWin));
    showToast(translate('polydesk_drop_started'));
    await ffi.fileModel.localController.sendFiles(items, target);
    final jobs = ffi.fileModel.jobController.jobTable;
    while (jobs.any(
        (j) => j.state == JobState.none || j.state == JobState.inProgress)) {
      await Future.delayed(const Duration(seconds: 1));
    }
    showToast(translate(jobs.any((j) => j.state == JobState.error)
        ? 'polydesk_drop_failed'
        : 'polydesk_drop_done'));
  } catch (e) {
    debugPrint('PolyDesk drop upload: $e');
    showToast(translate('polydesk_drop_failed'));
  } finally {
    ffi.close();
  }
}
