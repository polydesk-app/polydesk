import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:get/get.dart';
import 'package:uuid/uuid.dart';

import 'package:flutter_hbb/generated_bridge.dart'
    if (dart.library.html) 'package:flutter_hbb/web/bridge.dart';

/// PolyDesk (No. 51, stage 3): terminals on devices for an AI assistant on
/// this computer. Requests come from the local API (see polydesk_ai.rs); the
/// operator allows each terminal for a set time and can cut it off at once.
class PolyDeskAi {
  static final active = RxList<PolyDeskAiTerminal>();
  static var _next = 1;
  static const _outputMax = 64 * 1024;

  /// Called once by the main window.
  static void register() {
    platformFFI.registerEventHandler('polydesk_ai', 'polydesk_ai', (evt) async {
      // Not awaited: the operator's answer may take minutes, and other
      // global events must not wait for it.
      _serve(evt);
    });
  }

  static Future<void> _serve(Map<String, dynamic> evt) async {
    final req = int.tryParse('${evt['req']}') ?? 0;
    final args = evt['args'] is Map
        ? Map<String, dynamic>.from(evt['args'])
        : <String, dynamic>{};
    Map<String, dynamic> answer;
    try {
      answer = await _op('${evt['op']}', args);
    } catch (e) {
      answer = {'error': '$e'};
    }
    await bind.mainPolydeskAiReply(req: req, json: jsonEncode(answer));
  }

  static PolyDeskAiTerminal? _find(Map<String, dynamic> args) {
    final h = int.tryParse('${args['handle']}') ?? 0;
    return active.firstWhereOrNull((t) => t.handle == h);
  }

  static int _ms(Map<String, dynamic> args, int def, int max) =>
      (int.tryParse('${args['wait_ms'] ?? ''}') ?? def).clamp(0, max).toInt();

  static Future<Map<String, dynamic>> _op(
      String op, Map<String, dynamic> args) async {
    switch (op) {
      case 'list':
        return {'terminals': active.map((t) => t.toJson()).toList()};
      case 'open':
        return _open(args);
      case 'run':
        final t = _find(args);
        if (t == null) return {'error': 'No such terminal'};
        t.take();
        await t.send('${args['command'] ?? ''}\r');
        return {
          'output': await t.collect(_ms(args, 3000, 60000)),
          'closed': t.closed
        };
      case 'read':
        final t = _find(args);
        if (t == null) return {'error': 'No such terminal'};
        return {
          'output': await t.collect(_ms(args, 0, 60000)),
          'closed': t.closed
        };
      case 'close':
        final t = _find(args);
        if (t == null) return {'error': 'No such terminal'};
        await t.close();
        return {'closed': true};
    }
    return {'error': 'Unknown request'};
  }

  static Future<Map<String, dynamic>> _open(Map<String, dynamic> args) async {
    final device = '${args['device'] ?? ''}'.replaceAll(' ', '').trim();
    if (device.isEmpty) return {'error': 'No device'};
    final admin = args['admin'] == true;
    final minutes =
        (int.tryParse('${args['minutes'] ?? ''}') ?? 30).clamp(1, 240).toInt();
    await windowOnTop(null);
    final allowed = await gFFI.dialogManager.show<bool>(
        (setState, close, context) => CustomAlertDialog(
              title: Row(children: [
                const Icon(Icons.smart_toy_outlined, color: Colors.orange),
                const SizedBox(width: 8),
                Expanded(child: Text(translate('polydesk_ai_request_title'))),
              ]),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(translate('polydesk_ai_request_device')
                      .replaceAll('{}', _deviceName(device))),
                  const SizedBox(height: 6),
                  Text(translate(admin
                      ? 'polydesk_ai_mode_admin'
                      : 'polydesk_ai_mode_user')),
                  const SizedBox(height: 6),
                  Text(translate('polydesk_ai_request_minutes')
                      .replaceAll('{}', '$minutes')),
                  const SizedBox(height: 12),
                  Text(translate('polydesk_ai_request_tip'),
                      style: const TextStyle(fontSize: 12)),
                ],
              ),
              actions: [
                dialogButton('Decline',
                    onPressed: () => close(false), isOutline: true),
                dialogButton('Allow', onPressed: () => close(true)),
              ],
              onCancel: () => close(false),
            ),
        forceGlobal: true);
    if (allowed != true) return {'error': 'The operator declined'};
    final t = PolyDeskAiTerminal._(_next++, device, admin,
        DateTime.now().add(Duration(minutes: minutes)));
    final err = await t._start();
    if (err != null) {
      await t.close();
      return {'error': err};
    }
    active.add(t);
    return {...t.toJson(), 'output': await t.collect(1500)};
  }

  static String _deviceName(String id) {
    try {
      final p = jsonDecode(bind.mainGetPeerSync(id: id));
      final alias = '${p['options']?['alias'] ?? ''}';
      final host = '${p['info']?['hostname'] ?? ''}';
      final name = alias.isNotEmpty ? alias : host;
      return name.isEmpty ? id : '$name ($id)';
    } catch (_) {
      return id;
    }
  }

  static String _clean(String s) => s
      .replaceAll(
          RegExp(r'\x1B\[[0-9;?]*[ -/]*[@-~]|\x1B\][^\x07\x1B]*(\x07|\x1B\\)|\x1B[()][0-9A-Za-z]|\x1B[=>]'),
          '')
      .replaceAll('\r', '');
}

class PolyDeskAiTerminal {
  final int handle;
  final String device;
  final bool admin;
  final DateTime expires;
  // Far from the ids an operator's own terminal tabs use on that device.
  int get _terminalId => 900 + handle % 100;
  final SessionID _sessionId = Uuid().v4obj();
  StreamSubscription? _sub;
  Timer? _expiry;
  final _out = StringBuffer();
  var _lastData = DateTime.now();
  final _opened = Completer<String?>();
  bool closed = false;

  PolyDeskAiTerminal._(this.handle, this.device, this.admin, this.expires);

  Map<String, dynamic> toJson() => {
        'handle': handle,
        'device': device,
        'admin': admin,
        'expires': expires.toIso8601String(),
      };

  Future<String?> _start() async {
    if (admin) setEnvTerminalAdmin();
    bind.sessionAddSync(
      sessionId: _sessionId,
      id: device,
      isFileTransfer: false,
      isViewCamera: false,
      isPortForward: false,
      isRdp: false,
      isTerminal: true,
      switchUuid: '',
      forceRelay: false,
      password: '',
      isSharedPassword: false,
      connToken: bind.mainGetPeerConnToken(id: device),
      loginMethod: '',
    );
    _sub = bind.sessionStart(sessionId: _sessionId, id: device).listen((m) {
      if (m is EventToUI_Event) _onEvent(m.field0);
    });
    _expiry = Timer(expires.difference(DateTime.now()), close);
    return _opened.future
        .timeout(const Duration(seconds: 120), onTimeout: () => 'Timeout');
  }

  void _fail(String why) {
    if (!_opened.isCompleted) _opened.complete(why);
  }

  void _onEvent(String raw) {
    if (raw == 'close') {
      closed = true;
      _fail('Connection closed');
      return;
    }
    Map<String, dynamic> evt;
    try {
      evt = Map<String, dynamic>.from(jsonDecode(raw));
    } catch (_) {
      return;
    }
    switch (evt['name']) {
      case 'peer_info':
        bind.sessionOpenTerminal(
            sessionId: _sessionId, terminalId: _terminalId, rows: 40, cols: 160);
        break;
      case 'msgbox':
        final type = '${evt['type'] ?? ''}';
        // `input-password` is shown on the way to every operator key login.
        if (type == 're-input-password' || type.startsWith('terminal-admin-login')) {
          _fail('The device asks for a password: no operator key with the terminal right');
        } else if (type.contains('error')) {
          _fail('${evt['title'] ?? ''}: ${evt['text'] ?? ''}');
        }
        break;
      case 'terminal_response':
        if ('${evt['terminal_id']}' != '$_terminalId') return;
        switch (evt['type']) {
          case 'opened':
            final ok = evt['success'] == true || '${evt['success']}' == 'true';
            if (ok) {
              if (!_opened.isCompleted) _opened.complete(null);
            } else {
              _fail('${evt['message'] ?? 'Failed to open the terminal'}');
            }
            break;
          case 'data':
            _append(evt['data']);
            break;
          case 'closed':
            closed = true;
            break;
          case 'error':
            _out.write('\n[${evt['message'] ?? 'error'}]\n');
            break;
        }
        break;
    }
  }

  void _append(dynamic data) {
    String text;
    if (data is String) {
      try {
        text = utf8.decode(base64Decode(data), allowMalformed: true);
      } catch (_) {
        text = data;
      }
    } else if (data is List) {
      text = utf8.decode(List<int>.from(data), allowMalformed: true);
    } else {
      return;
    }
    _out.write(text);
    _lastData = DateTime.now();
  }

  Future<void> send(String data) async {
    if (closed) return;
    await bind.sessionSendTerminalInput(
        sessionId: _sessionId, terminalId: _terminalId, data: data);
  }

  /// Output so far, cleared; within [waitMs], waits until it goes quiet.
  Future<String> collect(int waitMs) async {
    final end = DateTime.now().add(Duration(milliseconds: waitMs));
    while (!closed && DateTime.now().isBefore(end)) {
      await Future.delayed(const Duration(milliseconds: 200));
      final quiet = DateTime.now().difference(_lastData).inMilliseconds;
      if (_out.isNotEmpty && quiet > 800) break;
    }
    return take();
  }

  String take() {
    var s = PolyDeskAi._clean(_out.toString());
    _out.clear();
    if (s.length > PolyDeskAi._outputMax) {
      s = s.substring(s.length - PolyDeskAi._outputMax);
    }
    return s;
  }

  Future<void> close() async {
    if (_expiry == null && closed) return;
    _expiry?.cancel();
    _expiry = null;
    closed = true;
    PolyDeskAi.active.remove(this);
    try {
      await bind.sessionCloseTerminal(
          sessionId: _sessionId, terminalId: _terminalId);
    } catch (_) {}
    await _sub?.cancel();
    await bind.sessionClose(sessionId: _sessionId);
  }
}

/// Red strip over the main window while an AI assistant holds a terminal.
class PolyDeskAiBanner extends StatelessWidget {
  const PolyDeskAiBanner({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      if (PolyDeskAi.active.isEmpty) return const SizedBox.shrink();
      final names = PolyDeskAi.active.map((t) {
        final until =
            '${t.expires.hour.toString().padLeft(2, '0')}:${t.expires.minute.toString().padLeft(2, '0')}';
        return '${PolyDeskAi._deviceName(t.device)} (${translate('polydesk_ai_until').replaceAll('{}', until)})';
      }).join(', ');
      return Container(
        color: const Color(0xFFDC2626),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(children: [
          const Icon(Icons.smart_toy_outlined, color: Colors.white, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(translate('polydesk_ai_active').replaceAll('{}', names),
                style: const TextStyle(color: Colors.white)),
          ),
          TextButton(
            style: TextButton.styleFrom(
                foregroundColor: Colors.white,
                side: const BorderSide(color: Colors.white)),
            onPressed: () async {
              for (final t in PolyDeskAi.active.toList()) {
                await t.close();
              }
            },
            child: Text(translate('Disconnect AI')),
          ),
        ]),
      );
    });
  }
}
