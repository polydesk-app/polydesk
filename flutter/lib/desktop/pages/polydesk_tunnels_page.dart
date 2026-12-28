import 'dart:async';
import 'dart:convert';

import 'package:desktop_multi_window/desktop_multi_window.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/desktop/pages/port_forward_page.dart';
import 'package:flutter_hbb/desktop/widgets/polydesk_sidebar.dart';
import 'package:flutter_hbb/desktop/widgets/tunnel_client_launcher.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:get/get.dart';

import 'polydesk_bg_tunnels.dart';

const _kOptionTunnels = 'polydesk-tunnels';
const _kTypes = ['rdp', 'ssh', 'vnc', 'tcp'];

/// A saved TCP tunnel: [id] is the device, [host]:[port] the target in its
/// network, [localPort] the port on this computer.
class PolyDeskTunnel {
  String name;
  String id;
  String type;
  String host;
  int port;
  int localPort;
  // PolyDesk (No. 9): started in the background when PolyDesk starts.
  bool autostart;

  PolyDeskTunnel(
      {this.name = '',
      required this.id,
      required this.type,
      this.host = 'localhost',
      required this.port,
      required this.localPort,
      this.autostart = false});

  factory PolyDeskTunnel.fromJson(Map<String, dynamic> j) => PolyDeskTunnel(
        name: '${j['name'] ?? ''}',
        id: '${j['id'] ?? ''}',
        type: _kTypes.contains(j['type']) ? j['type'] : 'tcp',
        host: '${j['host'] ?? 'localhost'}',
        port: int.tryParse('${j['port']}') ?? 0,
        localPort: int.tryParse('${j['localPort']}') ?? 0,
        autostart: j['autostart'] == true,
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'id': id,
        'type': type,
        'host': host,
        'port': port,
        'localPort': localPort,
        if (autostart) 'autostart': true,
      };

  String get title => name.isNotEmpty ? name : '$host:$port';
}

String polyDeskTunnelTypeLabel(String type) =>
    type == 'tcp' ? 'TCP' : type.toUpperCase();

int polyDeskDefaultPort(String type) {
  switch (type) {
    case 'rdp':
      return 3389;
    case 'ssh':
      return 22;
    case 'vnc':
      return 5900;
  }
  return 0;
}

int polyDeskDefaultLocalPort(String type, int port) {
  switch (type) {
    case 'rdp':
      return 13389;
    case 'ssh':
      return 12022;
    case 'vnc':
      return 15900;
  }
  return 20000 + port % 10000;
}

List<PolyDeskTunnel> loadPolyDeskTunnels() {
  final v = bind.mainGetLocalOption(key: _kOptionTunnels);
  if (v.trim().isEmpty) return [];
  try {
    return (jsonDecode(v) as List)
        .map((e) => PolyDeskTunnel.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  } catch (_) {
    return [];
  }
}

/// Bumped on every save, so an open Tunnels section reloads the list even
/// when the tunnel was added elsewhere (for example from Device network).
final polyDeskTunnelsRevision = ValueNotifier<int>(0);

Future<void> savePolyDeskTunnels(List<PolyDeskTunnel> list) async {
  await bind.mainSetLocalOption(
      key: _kOptionTunnels,
      value:
          list.isEmpty ? '' : jsonEncode(list.map((e) => e.toJson()).toList()));
  polyDeskTunnelsRevision.value++;
}

TunnelClientKind? _clientKind(PolyDeskTunnel t) {
  switch (t.type) {
    case 'rdp':
      return TunnelClientKind.rdp;
    case 'ssh':
      return TunnelClientKind.ssh;
    case 'vnc':
      return TunnelClientKind.vnc;
  }
  return tunnelClientKind(t.port);
}

/// Starts the tunnel in the background (No. 9) and, when asked, the matching
/// client once the local port is listening.
Future<void> startPolyDeskTunnel(BuildContext context, PolyDeskTunnel t,
    {bool openClient = true}) async {
  await PolyDeskBgTunnels.start(t);
  if (openClient) {
    Future.delayed(const Duration(seconds: 4), () => openPolyDeskTunnelClient(t));
  }
}

void openPolyDeskTunnelClient(PolyDeskTunnel t) {
  final kind = _clientKind(t);
  if (kind != null) openTunnelClient(kind, t.localPort);
}

String _plainId(String id) => id.replaceAll(' ', '');

/// Running rules of the background tunnels and of all open tunnel windows:
/// device id -> local ports.
Future<Map<String, Set<int>>> polyDeskRunningTunnels() async {
  final result = <String, Set<int>>{};
  PolyDeskBgTunnels.running().forEach(
      (id, ports) => result.putIfAbsent(id, () => {}).addAll(ports));
  for (final wid in rustDeskWinManager.portForwardWindowIds()) {
    try {
      final res =
          await DesktopMultiWindow.invokeMethod(wid, kPolyDeskTunnelRules, null);
      if (res is! String || res.isEmpty) continue;
      (jsonDecode(res) as Map).forEach((id, ports) {
        result.putIfAbsent(_plainId('$id'), () => {}).addAll(
            (ports as List).map((e) => int.tryParse('$e') ?? 0));
      });
    } catch (_) {
      // The window may be closing.
    }
  }
  return result;
}

Future<void> stopPolyDeskTunnel(PolyDeskTunnel t) async {
  await PolyDeskBgTunnels.stop(t);
  for (final wid in rustDeskWinManager.portForwardWindowIds()) {
    try {
      await DesktopMultiWindow.invokeMethod(wid, kPolyDeskTunnelStop,
          jsonEncode({'id': t.id, 'port': t.localPort}));
    } catch (_) {}
  }
}

class PolyDeskTunnelsPage extends StatefulWidget {
  const PolyDeskTunnelsPage({Key? key}) : super(key: key);

  @override
  State<PolyDeskTunnelsPage> createState() => _PolyDeskTunnelsPageState();
}

class _PolyDeskTunnelsPageState extends State<PolyDeskTunnelsPage> {
  List<PolyDeskTunnel> tunnels = loadPolyDeskTunnels();
  int? editing;
  final idCtrl = TextEditingController();
  final hostCtrl = TextEditingController(text: 'localhost');
  final portCtrl = TextEditingController(text: '3389');
  final localCtrl = TextEditingController(text: '13389');
  final nameCtrl = TextEditingController();
  String type = 'rdp';
  bool openClient = true;
  bool autostart = false;
  String msg = '';
  Map<String, Set<int>> running = {};
  Timer? _statusTimer;

  @override
  void initState() {
    super.initState();
    polyDeskTunnelsRevision.addListener(_reloadTunnels);
    PolyDeskBgTunnels.revision.addListener(_refreshStatus);
    _refreshStatus();
    _statusTimer =
        Timer.periodic(const Duration(seconds: 3), (_) => _refreshStatus());
  }

  Future<void> _refreshStatus() async {
    final r = await polyDeskRunningTunnels();
    if (mounted) setState(() => running = r);
  }

  bool _isRunning(PolyDeskTunnel t) =>
      running[_plainId(t.id)]?.contains(t.localPort) ?? false;

  void _reloadTunnels() {
    if (mounted) setState(() => tunnels = loadPolyDeskTunnels());
  }

  @override
  void dispose() {
    polyDeskTunnelsRevision.removeListener(_reloadTunnels);
    PolyDeskBgTunnels.revision.removeListener(_refreshStatus);
    _statusTimer?.cancel();
    for (final c in [idCtrl, hostCtrl, portCtrl, localCtrl, nameCtrl]) {
      c.dispose();
    }
    super.dispose();
  }

  void _setType(String t) {
    setState(() {
      type = t;
      final p = polyDeskDefaultPort(t);
      if (p != 0) portCtrl.text = '$p';
      final port = int.tryParse(portCtrl.text) ?? 0;
      localCtrl.text = '${polyDeskDefaultLocalPort(t, port)}';
    });
  }

  void _edit(int i) {
    final t = tunnels[i];
    setState(() {
      editing = i;
      idCtrl.text = t.id;
      hostCtrl.text = t.host;
      portCtrl.text = '${t.port}';
      localCtrl.text = '${t.localPort}';
      nameCtrl.text = t.name;
      type = t.type;
      autostart = t.autostart;
      msg = '';
    });
  }

  void _clear() {
    setState(() {
      editing = null;
      idCtrl.clear();
      nameCtrl.clear();
      hostCtrl.text = 'localhost';
      autostart = false;
      msg = '';
    });
    _setType('rdp');
  }

  Future<PolyDeskTunnel?> _save() async {
    final id = idCtrl.text.replaceAll(' ', '').trim();
    final port = int.tryParse(portCtrl.text.trim()) ?? 0;
    final local = int.tryParse(localCtrl.text.trim()) ?? 0;
    if (id.isEmpty ||
        port <= 0 ||
        port > 65535 ||
        local <= 0 ||
        local > 65535) {
      setState(() => msg = translate('Invalid rule'));
      return null;
    }
    final t = PolyDeskTunnel(
        name: nameCtrl.text.trim(),
        id: id,
        type: type,
        host: hostCtrl.text.trim().isEmpty ? 'localhost' : hostCtrl.text.trim(),
        port: port,
        localPort: local,
        autostart: autostart);
    setState(() {
      if (editing != null && editing! < tunnels.length) {
        tunnels[editing!] = t;
      } else {
        tunnels.add(t);
      }
    });
    await savePolyDeskTunnels(tunnels);
    _clear();
    return t;
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
      children: [
        Text(translate('Tunnels'),
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        Text(translate('tunnels_page_tip'),
            style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 18),
        if (tunnels.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(translate('No saved tunnels yet')),
          ),
        for (var i = 0; i < tunnels.length; i++) _tunnelCard(context, i),
        const SizedBox(height: 12),
        _form(context),
      ],
    );
  }

  BoxDecoration _cardDecoration(BuildContext context) => BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(14),
        boxShadow: const [BoxShadow(color: Color(0x140F172A), blurRadius: 3)],
      );

  Widget _tunnelCard(BuildContext context, int i) {
    final t = tunnels[i];
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: _cardDecoration(context),
      child: Row(children: [
        Container(
          width: 52,
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(
              color: const Color(0xFFCCFBF1),
              borderRadius: BorderRadius.circular(10)),
          child: Text(polyDeskTunnelTypeLabel(t.type),
              style: const TextStyle(
                  color: Color(0xFF115E59), fontWeight: FontWeight.w700)),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(t.title,
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text('${t.id} → ${t.host}:${t.port} · localhost:${t.localPort}',
                  style: Theme.of(context).textTheme.bodySmall),
              if (PolyDeskBgTunnels.error(t).isNotEmpty)
                Text(PolyDeskBgTunnels.error(t),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 12, color: Color(0xFFDC2626))),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(right: 12),
          child: Text(translate(_isRunning(t) ? 'Running' : 'Stopped'),
              style: TextStyle(
                  fontSize: 13,
                  color: _isRunning(t)
                      ? const Color(0xFF10B981)
                      : const Color(0xFF94A3B8))),
        ),
        if (_isRunning(t)) ...[
          if (_clientKind(t) != null)
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                  backgroundColor: kPdTeal, foregroundColor: Colors.white),
              onPressed: () => openPolyDeskTunnelClient(t),
              child: Text(translate('Open')),
            ),
          const SizedBox(width: 8),
          OutlinedButton(
            onPressed: () async {
              await stopPolyDeskTunnel(t);
              _refreshStatus();
            },
            child: Text(translate('Stop')),
          ),
        ] else
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: kPdTeal, foregroundColor: Colors.white),
            onPressed: () => startPolyDeskTunnel(context, t),
            child: Text(translate('Start')),
          ),
        const SizedBox(width: 8),
        OutlinedButton(
            onPressed: () => _edit(i), child: Text(translate('Edit'))),
        IconButton(
          tooltip: translate('Delete'),
          icon: const Icon(Icons.delete_outline),
          onPressed: () async {
            setState(() {
              tunnels.removeAt(i);
              if (editing == i) editing = null;
            });
            await savePolyDeskTunnels(tunnels);
          },
        ),
      ]),
    );
  }

  Widget _field(TextEditingController c, String label,
          {bool digits = false, double width = 0}) =>
      Padding(
        padding: const EdgeInsets.only(right: 12, bottom: 12),
        child: SizedBox(
          width: width > 0 ? width : null,
          child: TextField(
            controller: c,
            inputFormatters:
                digits ? [FilteringTextInputFormatter.digitsOnly] : null,
            decoration: InputDecoration(labelText: label),
          ).workaroundFreezeLinuxMint(),
        ),
      );

  Widget _form(BuildContext context) {
    final labels = {
      'rdp': 'RDP',
      'ssh': 'SSH',
      'vnc': 'VNC',
      'tcp': translate('Custom port'),
    };
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: _cardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(translate(editing == null ? 'New tunnel' : 'Edit'),
              style:
                  const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _kTypes
                .map((t) => PolyDeskChoice(
                      label: labels[t]!,
                      selected: type == t,
                      onTap: () => _setType(t),
                    ))
                .toList(),
          ),
          const SizedBox(height: 8),
          Wrap(children: [
            _field(idCtrl, translate('Device (ID or address)'), width: 260),
            _field(hostCtrl, translate('Computer in the device network'),
                width: 260),
            _field(portCtrl, translate('Port'), digits: true, width: 110),
            _field(localCtrl, translate('Local Port'),
                digits: true, width: 130),
            _field(nameCtrl, translate('Name'), width: 260),
          ]),
          Row(children: [
            Checkbox(
                value: openClient,
                onChanged: (v) => setState(() => openClient = v ?? true)),
            Text(translate('Open the client after start')),
            const SizedBox(width: 16),
            Checkbox(
                value: autostart,
                onChanged: (v) => setState(() => autostart = v ?? false)),
            Text(translate('Start with PolyDesk')),
          ]),
          if (msg.isNotEmpty)
            Text(msg, style: const TextStyle(color: Colors.red))
                .marginOnly(bottom: 8),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                  backgroundColor: kPdTeal, foregroundColor: Colors.white),
              onPressed: () async {
                final t = await _save();
                if (t != null && mounted) {
                  startPolyDeskTunnel(context, t, openClient: openClient);
                }
              },
              child: Text(translate('Save and start')),
            ),
            OutlinedButton(
                onPressed: () => _save(), child: Text(translate('Save'))),
            if (editing != null)
              TextButton(onPressed: _clear, child: Text(translate('Cancel'))),
          ]),
        ],
      ),
    );
  }
}
