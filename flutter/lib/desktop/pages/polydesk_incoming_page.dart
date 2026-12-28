import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/desktop/widgets/polydesk_sidebar.dart';
import 'package:flutter_hbb/models/platform_model.dart';

String _kindLabel(String kind) {
  if (kind.startsWith('tunnel:')) {
    return '${translate('Tunnel')} → ${kind.substring(7)}';
  }
  switch (kind) {
    case 'file':
      return translate('Files');
    case 'camera':
      return translate('Camera');
    case 'terminal':
      return translate('Terminal');
  }
  return translate('Screen');
}

String _loginLabel(String login) {
  if (login.startsWith('key:')) {
    return '${translate('Operator key')}: ${login.substring(4)}';
  }
  switch (login) {
    case 'password':
      return translate('Password');
    case 'approval':
      return translate('Approval');
    case 'session':
      return translate('Open session');
  }
  return '—';
}

String _two(int v) => v.toString().padLeft(2, '0');

String _time(int secs, {bool date = false}) {
  final t = DateTime.fromMillisecondsSinceEpoch(secs * 1000);
  final hm = '${_two(t.hour)}:${_two(t.minute)}';
  return date ? '${_two(t.day)}.${_two(t.month)} $hm' : hm;
}

String _duration(int secs) {
  final h = secs ~/ 3600;
  final m = (secs % 3600) ~/ 60;
  return h > 0 ? '$h ч ${_two(m)} мин' : '$m мин';
}

List<Map<String, dynamic>> _decode(String s) {
  try {
    return (jsonDecode(s) as List)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  } catch (_) {
    return [];
  }
}

/// Current incoming sessions and the connection log (design variant A).
class PolyDeskIncomingPage extends StatefulWidget {
  const PolyDeskIncomingPage({Key? key}) : super(key: key);

  @override
  State<PolyDeskIncomingPage> createState() => _PolyDeskIncomingPageState();
}

class _PolyDeskIncomingPageState extends State<PolyDeskIncomingPage> {
  List<Map<String, dynamic>> sessions = [];
  List<Map<String, dynamic>> journal = [];
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _refresh() {
    final s = _decode(bind.mainGetIncomingSessions());
    final j = _decode(bind.mainGetIncomingJournal());
    if (mounted) {
      setState(() {
        sessions = s;
        journal = j;
      });
    }
  }

  BoxDecoration _card(BuildContext context) => BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(14),
        boxShadow: const [BoxShadow(color: Color(0x140F172A), blurRadius: 3)],
      );

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
      children: [
        Text(translate('Incoming sessions'),
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
        const SizedBox(height: 18),
        Text(translate('Connected now'),
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        const SizedBox(height: 10),
        if (sessions.isEmpty)
          Text(translate('No one is connected'),
              style: Theme.of(context).textTheme.bodySmall),
        for (final s in sessions) _session(context, s),
        if (sessions.isNotEmpty)
          Text(translate('incoming_permissions_tip'),
              style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 24),
        Text(translate('Connection log'),
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        const SizedBox(height: 10),
        Container(
          decoration: _card(context),
          child: journal.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(translate('Empty'),
                      style: Theme.of(context).textTheme.bodySmall))
              : Column(
                  children: [
                    for (var i = 0; i < journal.length; i++) ...[
                      if (i > 0) const Divider(height: 1),
                      _journalRow(context, journal[i]),
                    ]
                  ],
                ),
        ),
      ],
    );
  }

  Widget _session(BuildContext context, Map<String, dynamic> s) {
    final name = '${s['name'] ?? ''}';
    final peerId = formatID('${s['peer_id'] ?? ''}');
    final authorized = s['authorized'] == true;
    final initials = name.trim().isEmpty
        ? '?'
        : name
            .trim()
            .split(RegExp(r'[\s@._-]+'))
            .where((e) => e.isNotEmpty)
            .take(2)
            .map((e) => e[0].toUpperCase())
            .join();
    Widget perm(String label, bool on) => Container(
          margin: const EdgeInsets.only(right: 6, top: 6),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: on ? const Color(0xFFCCFBF1) : const Color(0x14F87171),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text('${on ? '✓' : '✕'} $label',
              style: TextStyle(
                  fontSize: 12,
                  color: on ? const Color(0xFF115E59) : const Color(0xFFB91C1C))),
        );
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: _card(context),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 22,
            backgroundColor: kPdNavy,
            child: Text(initials,
                style: const TextStyle(
                    color: kPdTealLight, fontWeight: FontWeight.w700)),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('$name · $peerId',
                    style: const TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(
                    [
                      _kindLabel('${s['kind'] ?? ''}'),
                      _loginLabel('${s['login'] ?? ''}'),
                      if (authorized && s['since'] is int && s['since'] > 0)
                        _time(s['since'] as int),
                      if (!authorized) translate('Waiting for approval'),
                    ].join(' · '),
                    style: Theme.of(context).textTheme.bodySmall),
                Wrap(children: [
                  perm(translate('Keyboard and mouse'), s['keyboard'] == true),
                  perm(translate('Clipboard'), s['clipboard'] == true),
                  perm(translate('File transfer'), s['file'] == true),
                  perm(translate('Audio'), s['audio'] == true),
                ]),
              ],
            ),
          ),
          OutlinedButton(
            style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFFB91C1C)),
            onPressed: () async {
              final id = s['id'];
              if (id is int) {
                await bind.mainCloseIncomingSession(id: id);
              }
            },
            child: Text(translate('Disconnect')),
          ),
        ],
      ),
    );
  }

  Widget _journalRow(BuildContext context, Map<String, dynamic> e) {
    final event = '${e['event'] ?? ''}';
    final duration = e['duration'] is int ? e['duration'] as int : 0;
    final eventText = event == 'connected'
        ? translate('Connected')
        : event == 'disconnected'
            ? '${translate('Disconnected')}${duration > 0 ? ' · ${_duration(duration)}' : ''}'
            : translate('Not accepted');
    final small = Theme.of(context).textTheme.bodySmall;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(children: [
        SizedBox(
            width: 90,
            child: Text(e['time'] is int ? _time(e['time'], date: true) : '',
                style: small)),
        Expanded(
          flex: 3,
          child: Text(
              '${e['name'] ?? ''} (${formatID('${e['peer_id'] ?? ''}')})',
              overflow: TextOverflow.ellipsis),
        ),
        Expanded(
            flex: 2,
            child: Text(_loginLabel('${e['login'] ?? ''}'),
                overflow: TextOverflow.ellipsis, style: small)),
        Expanded(
            flex: 2,
            child: Text(_kindLabel('${e['kind'] ?? ''}'),
                overflow: TextOverflow.ellipsis, style: small)),
        Expanded(
            flex: 2,
            child: Text(eventText,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 13,
                    color: event == 'not accepted'
                        ? const Color(0xFFB91C1C)
                        : null))),
      ]),
    );
  }
}
