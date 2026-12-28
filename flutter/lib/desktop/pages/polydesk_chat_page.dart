import 'dart:convert';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../common/formatter/id_formatter.dart';
import '../../common/widgets/chat_page.dart';
import '../../consts.dart';
import '../../models/chat_model.dart';
import '../../models/model.dart';
import '../../models/peer_model.dart';
import '../../models/platform_model.dart';
import '../../models/state_model.dart';
import '../../utils/multi_window_manager.dart';
import '../widgets/tabbar_widget.dart';

/// PolyDesk (No. 22): opens the Chat window, with a tab for [id] if given.
/// Called in the main window, which knows the device list.
Future<void> polyDeskOpenChatWindow(String id) async {
  final seen = <String>{};
  final peers = <Map<String, String>>[];
  for (final list in [
    gFFI.favoritePeersModel.peers,
    gFFI.recentPeersModel.peers
  ]) {
    for (final Peer p in list) {
      if (peers.length >= 30 || !seen.add(p.id)) continue;
      final name = p.alias.isNotEmpty ? p.alias : p.hostname;
      peers.add({'id': p.id, 'name': name});
    }
  }
  await rustDeskWinManager.newPolyDeskChat(id.replaceAll(' ', ''), peers);
}

const _kStartKey = '';

/// The Chat window: one tab per device, plus a start tab to pick a device.
///
/// Each chat runs over a light file-transfer connection of its own; only the
/// chat of it is shown. With an open session of the same device the saved
/// session token is used, so there is no second sign-in.
class PolyDeskChatTabPage extends StatefulWidget {
  final Map<String, dynamic> params;
  const PolyDeskChatTabPage({Key? key, required this.params})
      : super(key: key);

  @override
  State<PolyDeskChatTabPage> createState() => _PolyDeskChatTabPageState();
}

class _PolyDeskChatTabPageState extends State<PolyDeskChatTabPage> {
  late final DesktopTabController tabController;
  final Map<String, FFI> _chats = {};
  final List<Map<String, String>> _peers = [];

  @override
  void initState() {
    super.initState();
    tabController =
        Get.put(DesktopTabController(tabType: DesktopTabType.polydeskChat));
    tabController.onSelected = (id) {
      WindowController.fromWindowId(_windowId())
          .setTitle(id.isEmpty ? getWindowName() : getWindowNameWithId(id));
    };
    tabController.onRemoved = (_, id) => _onRemoved(id);
    _takePeers(widget.params['peers']);
    _addStartTab();
    final id = '${widget.params['id'] ?? ''}';
    if (id.isNotEmpty) _start(id);

    rustDeskWinManager.setMethodHandler((call, fromWindowId) async {
      if (call.method == kWindowEventPolyDeskNewChat) {
        final args = jsonDecode(call.arguments);
        _takePeers(args['peers']);
        _addStartTab();
        windowOnTop(_windowId());
        final id = '${args['id'] ?? ''}';
        if (id.isNotEmpty) {
          _start(id);
        } else {
          tabController.jumpToByKey(_kStartKey);
        }
      } else if (call.method == 'onDestroy') {
        _closeAll();
      } else if (call.method == kWindowActionRebuild) {
        reloadCurrentWindow();
      }
      return null;
    });
    Future.delayed(Duration.zero, () {
      restoreWindowPosition(WindowType.Chat, windowId: _windowId());
    });
  }

  @override
  void dispose() {
    _closeAll();
    super.dispose();
  }

  // clear() does not call onRemoved, so the connections are closed here.
  void _closeAll() {
    for (final ffi in _chats.values) {
      ffi.close();
    }
    _chats.clear();
    tabController.clear();
  }

  // The window is hidden, not destroyed, on close and its tabs are cleared,
  // so a reopened window needs the start tab again.
  void _addStartTab() {
    if (tabController.state.value.tabs.any((e) => e.key == _kStartKey)) {
      return;
    }
    tabController.add(TabInfo(
        key: _kStartKey,
        label: _kStartKey,
        selectedIcon: Icons.add_comment,
        unselectedIcon: Icons.add_comment_outlined,
        closable: false,
        page: _StartPane(peers: _peers, onStart: _start)));
  }

  void _takePeers(dynamic list) {
    if (list is! List) return;
    _peers
      ..clear()
      ..addAll(list.map((e) => {
            'id': '${e['id'] ?? ''}',
            'name': '${e['name'] ?? ''}',
          }));
  }

  void _start(String id) {
    id = id.replaceAll(' ', '').trim();
    if (id.isEmpty) return;
    if (!_chats.containsKey(id)) {
      final ffi = FFI(null);
      ffi.start(id,
          isFileTransfer: true,
          connToken: bind.mainGetPeerConnToken(id: id));
      ffi.chatModel.changeCurrentKey(MessageKey(id, ChatModel.clientModeID));
      _chats[id] = ffi;
      tabController.add(TabInfo(
          key: id,
          label: id,
          selectedIcon: Icons.chat_bubble,
          unselectedIcon: Icons.chat_bubble_outline,
          page: _ChatPane(key: ValueKey(id), ffi: ffi)));
    } else {
      tabController.jumpToByKey(id);
    }
  }

  void _onRemoved(String id) {
    _chats.remove(id)?.close();
  }

  int _windowId() => widget.params['windowId'];

  @override
  Widget build(BuildContext context) {
    final child = Scaffold(
      backgroundColor: Theme.of(context).colorScheme.background,
      body: DesktopTab(
        controller: tabController,
        onWindowCloseButton: () async {
          _closeAll();
          return true;
        },
        selectedBorderColor: MyTheme.accent,
        labelGetter: (key) => key == _kStartKey
            ? RxString(translate('Chat'))
            : DesktopTab.tablabelGetter(key),
      ),
    );
    final tabWidget = isLinux
        ? buildVirtualWindowFrame(
            context,
            Scaffold(
                backgroundColor: Theme.of(context).colorScheme.background,
                body: child),
          )
        : workaroundWindowBorder(
            context,
            Container(
              decoration: BoxDecoration(
                  border: Border.all(color: MyTheme.color(context).border!)),
              child: child,
            ));
    return isMacOS || kUseCompatibleUiMode
        ? tabWidget
        : Obx(
            () => SubWindowDragToResizeArea(
              child: tabWidget,
              resizeEdgeSize: stateGlobal.resizeEdgeSize.value,
              enableResizeEdges: subWindowManagerEnableResizeEdges,
              windowId: stateGlobal.windowId,
            ),
          );
  }
}

/// Start tab: chat by ID or with a recent device.
class _StartPane extends StatefulWidget {
  final List<Map<String, String>> peers;
  final void Function(String id) onStart;
  const _StartPane({required this.peers, required this.onStart});

  @override
  State<_StartPane> createState() => _StartPaneState();
}

class _StartPaneState extends State<_StartPane> {
  final _idCtrl = TextEditingController();

  @override
  void dispose() {
    _idCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(translate('Chat'),
                  style: const TextStyle(
                      fontSize: 20, fontWeight: FontWeight.w700)),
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
                    onSubmitted: widget.onStart,
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  tooltip: translate('Start chat'),
                  icon: const Icon(Icons.send),
                  color: MyTheme.accent,
                  onPressed: () => widget.onStart(_idCtrl.text),
                ),
              ]),
              const SizedBox(height: 16),
              Text(translate('Recent sessions'),
                  style: Theme.of(context).textTheme.bodySmall),
              Expanded(
                child: ListView(
                  children: [
                    for (final p in widget.peers)
                      ListTile(
                        dense: true,
                        leading:
                            const Icon(Icons.chat_bubble_outline, size: 18),
                        title: Text(
                            p['name']!.isNotEmpty
                                ? p['name']!
                                : formatID(p['id']!),
                            overflow: TextOverflow.ellipsis),
                        subtitle: Text(formatID(p['id']!)),
                        onTap: () => widget.onStart(p['id']!),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One device tab: just the chat of its connection.
class _ChatPane extends StatefulWidget {
  final FFI ffi;
  const _ChatPane({Key? key, required this.ffi}) : super(key: key);

  @override
  State<_ChatPane> createState() => _ChatPaneState();
}

class _ChatPaneState extends State<_ChatPane>
    with AutomaticKeepAliveClientMixin {
  final _overlayKeyState = OverlayKeyState();

  @override
  void initState() {
    super.initState();
    widget.ffi.dialogManager.setOverlayState(_overlayKeyState);
  }

  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Overlay(key: _overlayKeyState.key, initialEntries: [
      OverlayEntry(
          builder: (context) => ChatPage(chatModel: widget.ffi.chatModel)),
    ]);
  }
}
