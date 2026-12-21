import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

import '../../common.dart';
import '../../common/formatter/id_formatter.dart';
import '../../common/widgets/chat_page.dart';
import '../../models/chat_model.dart';
import '../../models/model.dart';
import '../../models/peer_model.dart';
import '../../models/platform_model.dart';

/// PolyDesk (No. 22): chat with a device without opening its screen.
///
/// Each chat runs over a light file-transfer connection kept in the main
/// window; only the chat of it is shown. An open screen session of the same
/// device is reused, so there is no second sign-in.
class PolyDeskChatPage extends StatefulWidget {
  const PolyDeskChatPage({Key? key}) : super(key: key);

  @override
  State<PolyDeskChatPage> createState() => _PolyDeskChatPageState();
}

/// Set by the chat page: opens a chat with the device.
void Function(String id)? polyDeskStartChat;

/// Set by the main window: shows the Chat section and opens a chat there.
void Function(String id)? polyDeskShowChat;

class _PolyDeskChatPageState extends State<PolyDeskChatPage> {
  final Map<String, FFI> _chats = {};
  final _current = ''.obs;
  final _idCtrl = TextEditingController();
  final _overlayKeyState = OverlayKeyState();

  @override
  void initState() {
    super.initState();
    polyDeskStartChat = _start;
    polyDeskMainCloseConnection = (id) {
      final key = id ?? _current.value;
      if (_chats.containsKey(key) && mounted) _close(key);
    };
  }

  @override
  void dispose() {
    if (polyDeskStartChat == _start) polyDeskStartChat = null;
    polyDeskMainCloseConnection = null;
    for (final ffi in _chats.values) {
      ffi.close();
    }
    _chats.clear();
    _idCtrl.dispose();
    super.dispose();
  }

  void _start(String id) {
    id = id.replaceAll(' ', '').trim();
    if (id.isEmpty) return;
    if (!_chats.containsKey(id)) {
      final ffi = FFI(null);
      ffi.dialogManager.setOverlayState(_overlayKeyState);
      ffi.start(id,
          isFileTransfer: true,
          connToken: bind.mainGetPeerConnToken(id: id));
      ffi.chatModel.changeCurrentKey(MessageKey(id, ChatModel.clientModeID));
      _chats[id] = ffi;
    }
    _current.value = id;
    setState(() {});
  }

  void _close(String id) {
    final ffi = _chats.remove(id);
    ffi?.close();
    if (_current.value == id) {
      _current.value = _chats.keys.isEmpty ? '' : _chats.keys.first;
    }
    setState(() {});
  }

  String _name(String id) {
    for (final list in [
      gFFI.favoritePeersModel.peers,
      gFFI.recentPeersModel.peers
    ]) {
      for (final Peer p in list) {
        if (p.id == id) {
          if (p.alias.isNotEmpty) return p.alias;
          if (p.hostname.isNotEmpty) return p.hostname;
        }
      }
    }
    return formatID(id);
  }

  @override
  Widget build(BuildContext context) {
    return Overlay(key: _overlayKeyState.key, initialEntries: [
      OverlayEntry(builder: (context) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(width: 280, child: _left(context)),
            const VerticalDivider(width: 1),
            Expanded(child: Obx(() => _right(context, _current.value))),
          ],
        );
      })
    ]);
  }

  Widget _left(BuildContext context) {
    final recent = <Peer>[
      ...gFFI.favoritePeersModel.peers,
      ...gFFI.recentPeersModel.peers,
    ];
    final seen = <String>{};
    final quick = recent.where((p) => seen.add(p.id)).take(20).toList();
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(translate('Chat'),
              style:
                  const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _idCtrl,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: translate('ID'),
                  border: const OutlineInputBorder(),
                ),
                onSubmitted: _start,
              ),
            ),
            const SizedBox(width: 8),
            IconButton(
              tooltip: translate('Start chat'),
              icon: const Icon(Icons.send),
              color: MyTheme.accent,
              onPressed: () => _start(_idCtrl.text),
            ),
          ]),
          const SizedBox(height: 12),
          if (_chats.isNotEmpty) ...[
            Text(translate('Open chats'),
                style: Theme.of(context).textTheme.bodySmall),
            for (final id in _chats.keys)
              Obx(() => ListTile(
                    dense: true,
                    selected: _current.value == id,
                    selectedTileColor: const Color(0xFFCCFBF1),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8)),
                    leading: const Icon(Icons.chat_bubble_outline, size: 18),
                    title: Text(_name(id), overflow: TextOverflow.ellipsis),
                    trailing: IconButton(
                      tooltip: translate('Close'),
                      icon: const Icon(Icons.close, size: 16),
                      onPressed: () => _close(id),
                    ),
                    onTap: () => _current.value = id,
                  )),
            const Divider(),
          ],
          Text(translate('Recent sessions'),
              style: Theme.of(context).textTheme.bodySmall),
          Expanded(
            child: ListView(
              children: [
                for (final p in quick)
                  ListTile(
                    dense: true,
                    title: Text(_name(p.id), overflow: TextOverflow.ellipsis),
                    subtitle: Text(formatID(p.id)),
                    onTap: () => _start(p.id),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _right(BuildContext context, String id) {
    final ffi = _chats[id];
    if (ffi == null) {
      return Center(
        child: Text(translate('polydesk_chat_empty'),
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 48,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          alignment: Alignment.centerLeft,
          child: Text('${_name(id)} · ${formatID(id)}',
              style:
                  const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
        ),
        const Divider(height: 1),
        Expanded(
          child: ChangeNotifierProvider.value(
            value: ffi.chatModel,
            child: ChatPage(chatModel: ffi.chatModel),
          ),
        ),
      ],
    );
  }
}
