import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../models/platform_model.dart';
import '../pages/polydesk_tunnels_page.dart';

/// PolyDesk (No. 10): asks a device which hosts and open ports it sees in its
/// own network. The request is a tunnel to the pseudo target `polydesk-scan`,
/// so it needs the operator key like any tunnel.
const String kPolyDeskScanHost = 'polydesk-scan';

Future<void> showPolyDeskNetworkScan(BuildContext context, String id) async {
  final status = translate('polydesk_scan_running').obs;
  final result = Rxn<Map<String, dynamic>>();
  PolyDeskTunnel? tunnel;
  var cancelled = false;

  Future<void> stop() async {
    final t = tunnel;
    tunnel = null;
    if (t == null) return;
    await stopPolyDeskTunnel(t);
    // The rule may outlive a tunnel window that never opened.
    await bind.mainRemovePeerPortForward(id: t.id, localPort: t.localPort);
  }

  () async {
    try {
      final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = probe.port;
      await probe.close();
      final t = PolyDeskTunnel(
          id: id, type: 'tcp', host: kPolyDeskScanHost, port: 1, localPort: port);
      tunnel = t;
      // ignore: use_build_context_synchronously
      await startPolyDeskTunnel(context, t, openClient: false);
      Socket? sock;
      for (var i = 0; i < 40 && sock == null && !cancelled; i++) {
        await Future.delayed(const Duration(seconds: 1));
        try {
          sock = await Socket.connect(InternetAddress.loopbackIPv4, port,
              timeout: const Duration(seconds: 1));
        } catch (_) {}
      }
      if (sock == null) {
        if (!cancelled) status.value = translate('polydesk_scan_failed');
        return;
      }
      final bytes = <int>[];
      await sock
          .timeout(const Duration(seconds: 90))
          .forEach(bytes.addAll)
          .catchError((_) {});
      sock.destroy();
      if (cancelled) return;
      final text = utf8.decode(bytes, allowMalformed: true).trim();
      if (text.isEmpty) {
        status.value = translate('polydesk_scan_failed');
        return;
      }
      result.value = jsonDecode(text) as Map<String, dynamic>;
    } catch (e) {
      if (!cancelled) status.value = '${translate('polydesk_scan_failed')} ($e)';
    } finally {
      await stop();
    }
  }();

  await gFFI.dialogManager.show((setState, close, context) {
    void done() {
      cancelled = true;
      stop();
      close();
    }

    return CustomAlertDialog(
      title: Text('${translate('Device network')} · $id'),
      content: SizedBox(
        width: 560,
        height: 420,
        child: Obx(() {
          final r = result.value;
          if (r == null) {
            return Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (status.value == translate('polydesk_scan_running'))
                  const CircularProgressIndicator().marginOnly(bottom: 16),
                Text(status.value, textAlign: TextAlign.center),
              ]),
            );
          }
          final nets = (r['networks'] as List? ?? []).join(', ');
          final hosts = (r['hosts'] as List? ?? [])
              .whereType<Map>()
              .toList(growable: false);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('${translate('Networks')}: $nets',
                  style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 8),
              Expanded(
                child: hosts.isEmpty
                    ? Center(child: Text(translate('polydesk_scan_empty')))
                    : ListView.separated(
                        itemCount: hosts.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (context, i) =>
                            _hostRow(context, id, hosts[i]),
                      ),
              ),
            ],
          );
        }),
      ),
      actions: [dialogButton('Close', onPressed: done)],
      onCancel: done,
    );
  });
}

Widget _hostRow(BuildContext context, String id, Map host) {
  final ip = '${host['ip'] ?? ''}';
  final mac = '${host['mac'] ?? ''}';
  final ports = (host['ports'] as List? ?? [])
      .map((e) => int.tryParse('$e') ?? 0)
      .where((p) => p > 0)
      .toList();
  final isSelf = host['self'] == true;
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 150,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(isSelf ? '$ip (${translate('this device')})' : ip,
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              if (mac.isNotEmpty)
                Text(mac, style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
        Expanded(
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              if (ports.isEmpty)
                Text(translate('No open ports found'),
                    style: Theme.of(context).textTheme.bodySmall),
              for (final p in ports)
                ActionChip(
                  label: Text(_portLabel(p)),
                  tooltip: translate('Add tunnel'),
                  onPressed: () => _addTunnel(id, ip, p),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}

String _portLabel(int port) {
  const names = {
    21: 'FTP',
    22: 'SSH',
    23: 'Telnet',
    80: 'HTTP',
    139: 'NetBIOS',
    443: 'HTTPS',
    445: 'SMB',
    3306: 'MySQL',
    3389: 'RDP',
    5432: 'PostgreSQL',
    5900: 'VNC',
    8006: 'Proxmox',
    8080: 'HTTP',
    8443: 'HTTPS',
    9100: 'Printer',
  };
  final n = names[port];
  return n == null ? '$port' : '$n $port';
}

Future<void> _addTunnel(String id, String ip, int port) async {
  final type = port == 3389
      ? 'rdp'
      : port == 22
          ? 'ssh'
          : port == 5900
              ? 'vnc'
              : 'tcp';
  final list = loadPolyDeskTunnels();
  final used = list.map((e) => e.localPort).toSet();
  var local = port < 1024 ? 10000 + port : port + 10000;
  while (used.contains(local) || local > 65535) {
    local = local >= 65535 ? 20000 : local + 1;
  }
  list.add(PolyDeskTunnel(
      name: '$ip ${_portLabel(port)}',
      id: id,
      type: type,
      host: ip,
      port: port,
      localPort: local));
  await savePolyDeskTunnels(list);
  showToast(translate('polydesk_scan_tunnel_added'));
}
