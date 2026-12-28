import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../common/formatter/id_formatter.dart';
import '../../consts.dart';
import '../../models/platform_model.dart';
import 'operator_keys.dart';
import 'polydesk_sidebar.dart';

/// PolyDesk (No. 45): the server hands a key request to the CM as a chat line
/// with this prefix (see `CM_REQUEST_PREFIX` in operator_auth.rs).
const kPolyDeskOperatorRequestPrefix = '\u0001polydesk-operator-request:';

/// Shows the key request of connection [connId] instead of a chat line.
/// Returns false when [text] is an ordinary chat message.
bool polyDeskHandleOperatorRequest(int connId, String text) {
  if (!text.startsWith(kPolyDeskOperatorRequestPrefix)) return false;
  final parsed = parseOperatorRequestCode(
      text.substring(kPolyDeskOperatorRequestPrefix.length));
  if (parsed == null) return true;
  final client = gFFI.serverModel.clients.firstWhereOrNull((e) => e.id == connId);
  final who = client == null
      ? ''
      : '${client.name} (${formatID(client.peerId)})';
  bind.cmPolydeskJournal(connId: connId, event: 'key requested: ${parsed[1]}');
  _showRequest(connId, parsed[0], parsed[1], who);
  return true;
}

void _showRequest(int connId, String pk, String keyName, String who) {
  final nameCtrl = TextEditingController(text: keyName);
  final expiresCtrl = TextEditingController();
  final perms = {
    for (final p in kOperatorPerms) p[0]: !kOperatorOptInPerms.contains(p[0])
  };
  final dateRe = RegExp(r'^\d{4}-\d{2}-\d{2}$');
  final isAdmin = bind.cmPolydeskUserIsAdmin();
  final bool fixed = isOptionFixed(kOptionOperatorKeys) == true;
  var msg = '';
  gFFI.dialogManager.show((setState, close, context) {
    void decline() {
      bind.cmSendChat(connId: connId, msg: translate('polydesk_key_declined'));
      bind.cmPolydeskJournal(connId: connId, event: 'key declined: $keyName');
      close();
    }

    void allow() async {
      if (!isAdmin || fixed) return;
      final exp = expiresCtrl.text.trim();
      if (exp.isNotEmpty && !dateRe.hasMatch(exp)) {
        setState(() => msg = translate('Expiry date (YYYY-MM-DD, optional)'));
        return;
      }
      final name =
          nameCtrl.text.trim().isEmpty ? keyName : nameCtrl.text.trim();
      final list = loadOperatorList()..removeWhere((e) => e['pk'] == pk);
      list.add({
        'name': name,
        'pk': pk,
        'expires': exp,
        'enabled': true,
        ...perms,
      });
      await bind.mainSetOption(key: kOptionOperatorKeys, value: jsonEncode(list));
      bind.cmSendChat(connId: connId, msg: translate('polydesk_key_added'));
      bind.cmPolydeskJournal(connId: connId, event: 'key added: $name');
      close();
    }

    return CustomAlertDialog(
      title: Text(translate('Key access request')),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (who.isNotEmpty) Text(who),
            const SizedBox(height: 4),
            Text(translate('polydesk_key_request_tip')),
            const SizedBox(height: 8),
            Text('${translate('Fingerprint')}: ${operatorKeyFingerprint(pk)}',
                style: const TextStyle(color: Color(0xFF059669))),
            TextField(
              controller: nameCtrl,
              decoration: InputDecoration(labelText: translate('Name')),
            ),
            TextField(
              controller: expiresCtrl,
              decoration: InputDecoration(
                  labelText: translate('Expiry date (YYYY-MM-DD, optional)')),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: kOperatorPerms
                  .map((p) => PolyDeskChoice(
                        label: translate(p[1]),
                        selected: perms[p[0]] == true,
                        onTap: () => setState(
                            () => perms[p[0]] = !(perms[p[0]] ?? true)),
                      ))
                  .toList(),
            ),
            if (!isAdmin || fixed) ...[
              const SizedBox(height: 10),
              Text(
                  translate(fixed
                      ? 'polydesk_key_list_fixed'
                      : 'polydesk_key_admin_only'),
                  style: const TextStyle(color: Color(0xFFDC2626))),
            ],
            if (msg.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(msg, style: const TextStyle(color: Color(0xFFDC2626))),
            ],
          ],
        ),
      ),
      actions: [
        dialogButton('Decline', onPressed: decline, isOutline: true),
        dialogButton('Allow', onPressed: isAdmin && !fixed ? allow : null),
      ],
      onSubmit: isAdmin && !fixed ? allow : null,
      onCancel: decline,
    );
  });
}
