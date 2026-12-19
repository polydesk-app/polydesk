import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:url_launcher/url_launcher.dart';

const String _kSshUserOption = 'tunnel-ssh-user';

enum TunnelClientKind { rdp, ssh, vnc, http, https }

TunnelClientKind? tunnelClientKind(int remotePort) {
  if (remotePort == 3389) return TunnelClientKind.rdp;
  if (remotePort == 22) return TunnelClientKind.ssh;
  if (remotePort >= 5900 && remotePort <= 5999) return TunnelClientKind.vnc;
  if (remotePort == 80 || remotePort == 8080) return TunnelClientKind.http;
  if (remotePort == 443 || remotePort == 8443) return TunnelClientKind.https;
  return null;
}

String tunnelClientLabel(TunnelClientKind kind) {
  switch (kind) {
    case TunnelClientKind.rdp:
      return 'RDP';
    case TunnelClientKind.ssh:
      return 'SSH';
    case TunnelClientKind.vnc:
      return 'VNC';
    case TunnelClientKind.http:
    case TunnelClientKind.https:
      return translate('Browser');
  }
}

/// Opens the client that fits [kind] on the local end of a tunnel.
Future<void> openTunnelClient(TunnelClientKind kind, int localPort) async {
  try {
    switch (kind) {
      case TunnelClientKind.rdp:
        await _openRdp(localPort);
        break;
      case TunnelClientKind.ssh:
        await _openSsh(localPort);
        break;
      case TunnelClientKind.vnc:
        await _openVnc(localPort);
        break;
      case TunnelClientKind.http:
        await launchUrl(Uri.parse('http://localhost:$localPort'));
        break;
      case TunnelClientKind.https:
        await launchUrl(Uri.parse('https://localhost:$localPort'));
        break;
    }
  } catch (e) {
    debugPrint('open tunnel client failed: $e');
    showToast('${translate('Failed to start the client')}: $e');
  }
}

Future<bool> _tryStart(String exe, List<String> args) async {
  try {
    await Process.start(exe, args, mode: ProcessStartMode.detached);
    return true;
  } catch (_) {
    return false;
  }
}

Future<void> _openRdp(int port) async {
  if (Platform.isWindows) {
    await Process.start('mstsc', ['/v:localhost:$port'],
        mode: ProcessStartMode.detached);
  } else if (Platform.isMacOS) {
    await launchUrl(
        Uri.parse('rdp://full%20address=s:localhost:$port&prompt%20for%20credentials=i:1'));
  } else {
    if (await _tryStart('xfreerdp3', ['/v:localhost:$port'])) return;
    if (await _tryStart('xfreerdp', ['/v:localhost:$port'])) return;
    if (await _tryStart('remmina', ['-c', 'rdp://localhost:$port'])) return;
    throw 'xfreerdp / remmina';
  }
}

Future<void> _openVnc(int port) async {
  if (!Platform.isMacOS) {
    // TigerVNC, TightVNC and RealVNC viewers all take HOST::PORT.
    if (await _tryStart('vncviewer', ['localhost::$port'])) return;
  }
  if (!await launchUrl(Uri.parse('vnc://localhost:$port'))) {
    throw 'vncviewer';
  }
}

Future<void> _openSsh(int port) async {
  final user = await _askSshUser();
  if (user == null) return;
  final target = user.isEmpty ? 'localhost' : '$user@localhost';
  final cmd = ['ssh', '-p', '$port', target];
  if (Platform.isWindows) {
    await Process.start('cmd', ['/c', 'start', '', ...cmd],
        mode: ProcessStartMode.detached);
  } else if (Platform.isMacOS) {
    await Process.start('osascript', [
      '-e',
      'tell application "Terminal" to do script "${cmd.join(' ')}"',
      '-e',
      'tell application "Terminal" to activate'
    ]);
  } else {
    if (await _tryStart('x-terminal-emulator', ['-e', ...cmd])) return;
    if (await _tryStart('gnome-terminal', ['--', ...cmd])) return;
    if (await _tryStart('konsole', ['-e', ...cmd])) return;
    if (await _tryStart('xterm', ['-e', ...cmd])) return;
    throw 'terminal';
  }
}

final _userRe = RegExp(r'^[A-Za-z0-9._\\-]*$');

Future<String?> _askSshUser() async {
  final controller = TextEditingController(
      text: bind.mainGetLocalOption(key: _kSshUserOption));
  var error = '';
  return gFFI.dialogManager.show<String?>((setState, close, context) {
    submit() {
      final user = controller.text.trim();
      if (!_userRe.hasMatch(user)) {
        setState(() => error = translate('Invalid user name'));
        return;
      }
      bind.mainSetLocalOption(key: _kSshUserOption, value: user);
      close(user);
    }

    return CustomAlertDialog(
      title: const Text('SSH'),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: InputDecoration(
          labelText: translate('Username'),
          errorText: error.isEmpty ? null : error,
        ),
        onSubmitted: (_) => submit(),
      ).workaroundFreezeLinuxMint(),
      actions: [
        dialogButton('Cancel', onPressed: () => close(null), isOutline: true),
        dialogButton('OK', onPressed: submit),
      ],
      onSubmit: submit,
      onCancel: () => close(null),
    );
  });
}
