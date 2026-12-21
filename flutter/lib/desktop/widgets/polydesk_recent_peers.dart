import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/polydesk_sidebar.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:provider/provider.dart';

/// Recent devices as cards (design variant A): status, name, ID and quick
/// connection buttons.
class PolyDeskRecentPeers extends StatefulWidget {
  const PolyDeskRecentPeers({Key? key}) : super(key: key);

  @override
  State<PolyDeskRecentPeers> createState() => _PolyDeskRecentPeersState();
}

class _PolyDeskRecentPeersState extends State<PolyDeskRecentPeers> {
  String _queriedIds = '';

  @override
  void initState() {
    super.initState();
    bind.mainLoadRecentPeers();
  }

  void _queryOnlines(List<Peer> peers) {
    final ids = peers.map((e) => e.id).join(',');
    if (ids == _queriedIds || peers.isEmpty) return;
    _queriedIds = ids;
    bind.queryOnlines(ids: peers.map((e) => e.id).toList(growable: false));
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider.value(
      value: gFFI.recentPeersModel,
      child: Consumer<Peers>(builder: (context, model, _) {
        final peers = model.peers;
        _queryOnlines(peers);
        if (peers.isEmpty) {
          return Text(translate('Empty'),
              style: Theme.of(context).textTheme.bodySmall);
        }
        return LayoutBuilder(builder: (context, c) {
          final cols = c.maxWidth >= 640 ? 2 : 1;
          final w = (c.maxWidth - 12 * (cols - 1)) / cols;
          return SingleChildScrollView(
            child: Wrap(
              spacing: 12,
              runSpacing: 12,
              children: peers
                  .map((p) => SizedBox(width: w, child: _card(context, p)))
                  .toList(),
            ),
          );
        });
      }),
    );
  }

  Widget _card(BuildContext context, Peer p) {
    final name = p.alias.isNotEmpty
        ? p.alias
        : (p.hostname.isNotEmpty ? p.hostname : formatID(p.id));
    final sub = [
      formatID(p.id),
      if (p.platform.isNotEmpty) p.platform,
    ].join(' · ');
    final isWin = p.platform == kPeerPlatformWindows;
    Widget button(String label, VoidCallback onPressed, {bool primary = false}) =>
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: primary
              ? ElevatedButton(
                  style: ElevatedButton.styleFrom(
                      backgroundColor: kPdTeal, foregroundColor: Colors.white),
                  onPressed: onPressed,
                  child: Text(label))
              : OutlinedButton(onPressed: onPressed, child: Text(label)),
        );
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(14),
        boxShadow: const [BoxShadow(color: Color(0x140F172A), blurRadius: 3)],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(
                  color: p.online
                      ? const Color(0xFF10B981)
                      : const Color(0xFF94A3B8),
                  shape: BoxShape.circle),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(name,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w700)),
            ),
          ]),
          const SizedBox(height: 4),
          Text(sub, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 12),
          Wrap(runSpacing: 8, children: [
            button(translate('Screen'), () => connect(context, p.id),
                primary: true),
            button(translate('Files'),
                () => connect(context, p.id, isFileTransfer: true)),
            if (isWindows && isWin)
              button('RDP', () => connect(context, p.id, isRDP: true)),
          ]),
        ],
      ),
    );
  }
}
