import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:uuid/uuid.dart';

import 'package:flutter_hbb/generated_bridge.dart'
    if (dart.library.html) 'package:flutter_hbb/web/bridge.dart';

import 'polydesk_tunnels_page.dart';

/// PolyDesk (No. 9): tunnels that run in the main window's process without a
/// window of their own. One port-forward session per device carries all its
/// rules; closing the main window only hides it, so the tunnels keep running
/// until PolyDesk quits.
class PolyDeskBgTunnels {
  static final _devices = <String, _BgDevice>{};
  // Rules the user wants running, by `id:port`; a failed rule is retried while
  // it is still here.
  static final _wanted = <String, PolyDeskTunnel>{};
  static final _errors = <String, String>{};

  /// Bumped on every change, for the Tunnels section.
  static final revision = ValueNotifier<int>(0);

  static String _plain(String id) => id.replaceAll(' ', '');
  static String _key(String id, int port) => '${_plain(id)}:$port';

  static Map<String, Set<int>> running() => {
        for (final d in _devices.values)
          if (d.rules.isNotEmpty) d.id: d.rules.keys.toSet()
      };

  static String error(PolyDeskTunnel t) => _errors[_key(t.id, t.localPort)] ?? '';

  static void _changed() => revision.value++;

  static Future<void> start(PolyDeskTunnel t) async {
    final id = _plain(t.id);
    final key = _key(id, t.localPort);
    _wanted[key] = t;
    _errors.remove(key);
    final d = _devices[id];
    if (d != null) {
      d.rules[t.localPort] = t;
      // The rule may be saved for the device already; the session skips those.
      await bind.sessionRemovePortForward(
          sessionId: d.sessionId, localPort: t.localPort);
      await bind.sessionAddPortForward(
          sessionId: d.sessionId,
          localPort: t.localPort,
          remoteHost: t.host,
          remotePort: t.port);
    } else {
      await _open(id, [t]);
    }
    _changed();
  }

  static Future<void> stop(PolyDeskTunnel t) async {
    final id = _plain(t.id);
    final key = _key(id, t.localPort);
    _wanted.remove(key);
    _errors.remove(key);
    final d = _devices[id];
    if (d != null && d.rules.remove(t.localPort) != null) {
      await bind.sessionRemovePortForward(
          sessionId: d.sessionId, localPort: t.localPort);
      if (d.rules.isEmpty) await _close(d);
    }
    _changed();
  }

  /// Starts the saved tunnels marked to start with PolyDesk.
  static Future<void> autostart() async {
    for (final t in loadPolyDeskTunnels().where((t) => t.autostart)) {
      await start(t);
    }
  }

  static Future<void> _open(String id, List<PolyDeskTunnel> rules) async {
    final d = _BgDevice(id, Uuid().v4obj());
    _devices[id] = d;
    bind.sessionAddSync(
      sessionId: d.sessionId,
      id: id,
      isFileTransfer: false,
      isViewCamera: false,
      isPortForward: true,
      isRdp: false,
      isTerminal: false,
      switchUuid: '',
      forceRelay: false,
      password: '',
      isSharedPassword: false,
      connToken: bind.mainGetPeerConnToken(id: id),
      loginMethod: '',
    );
    // The session starts every rule saved for the device; keep only ours.
    try {
      final config = jsonDecode(bind.mainGetPeerSync(id: id));
      for (final e in (config['port_forwards'] as List? ?? [])) {
        final port = int.tryParse('${(e as List).first}') ?? 0;
        if (port > 0) {
          await bind.sessionRemovePortForward(
              sessionId: d.sessionId, localPort: port);
        }
      }
    } catch (_) {}
    for (final t in rules) {
      d.rules[t.localPort] = t;
      await bind.sessionAddPortForward(
          sessionId: d.sessionId,
          localPort: t.localPort,
          remoteHost: t.host,
          remotePort: t.port);
    }
    d.sub = bind
        .sessionStart(sessionId: d.sessionId, id: id)
        .listen((m) {
      if (m is EventToUI_Event) _onEvent(d, m.field0);
    });
    debugPrint('PolyDesk background tunnels to $id: ${d.rules.keys}');
  }

  static Future<void> _close(_BgDevice d) async {
    _devices.remove(d.id);
    await d.sub?.cancel();
    await bind.sessionClose(sessionId: d.sessionId);
  }

  static void _onEvent(_BgDevice d, String raw) {
    if (!identical(_devices[d.id], d)) return;
    if (raw == 'close') {
      // The session ended under the tunnels: bring them back in a while.
      final rules = d.rules.values.toList();
      _devices.remove(d.id);
      for (final t in rules) {
        _errors[_key(t.id, t.localPort)] = translate('polydesk_tunnel_reconnecting');
      }
      _retry(rules, const Duration(seconds: 10));
      _changed();
      return;
    }
    Map<String, dynamic> evt;
    try {
      evt = Map<String, dynamic>.from(jsonDecode(raw));
    } catch (_) {
      return;
    }
    if (evt['name'] != 'msgbox') return;
    final type = '${evt['type'] ?? ''}';
    final title = '${evt['title'] ?? ''}';
    final text = '${evt['text'] ?? ''}';
    // An empty password always shows `input-password` on the way to the
    // operator key login, so only a refused login means the key is not taken.
    // The listener stays: the next connection tries again.
    if (type == 're-input-password') {
      for (final t in d.rules.values) {
        _errors[_key(t.id, t.localPort)] =
            translate('polydesk_tunnel_needs_key');
      }
      _changed();
      return;
    }
    if (!type.contains('error')) return;
    final failed = RegExp(r'Failed to listen on (\d+)').firstMatch(text);
    if (failed != null) {
      // The local port is taken: that rule's listener is gone.
      final port = int.tryParse(failed.group(1)!) ?? 0;
      final t = d.rules.remove(port);
      if (t != null) {
        _errors[_key(t.id, port)] = text;
        _retry([t], const Duration(seconds: 30));
        if (d.rules.isEmpty) _close(d);
      }
    } else {
      // One connection through the tunnel failed; the listener stays and the
      // next connection tries again.
      final msg = title.isEmpty ? translate(text) : '${translate(title)}: ${translate(text)}';
      for (final t in d.rules.values) {
        _errors[_key(t.id, t.localPort)] = msg;
      }
    }
    _changed();
  }

  static void _retry(List<PolyDeskTunnel> rules, Duration after) {
    Timer(after, () async {
      for (final t in rules) {
        final key = _key(t.id, t.localPort);
        if (identical(_wanted[key], t) &&
            !(_devices[_plain(t.id)]?.rules.containsKey(t.localPort) ??
                false)) {
          await start(t);
        }
      }
    });
  }
}

class _BgDevice {
  final String id;
  final SessionID sessionId;
  final rules = <int, PolyDeskTunnel>{};
  StreamSubscription? sub;

  _BgDevice(this.id, this.sessionId);
}
