import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/platform_model.dart';

const _kRequestCodePrefix = 'PDOP1';
const _kModes = ['', 'either', 'key', 'both'];
const _kModeLabels = [
  'Password only',
  'Key or password',
  'Key only',
  'Key and password'
];
// Per-operator permissions: entry field and label. Missing fields mean allowed.
const _kPerms = [
  ['control', 'Keyboard and mouse'],
  ['clipboard', 'Clipboard'],
  ['file', 'File transfer'],
  ['tunnel', 'Tunnels'],
  ['terminal', 'Terminal'],
];

/// Same grouping as the Rust side, so both computers show the same text.
String operatorKeyFingerprint(String pk) {
  final s = pk.length > 16 ? pk.substring(0, 16) : pk;
  final groups = <String>[];
  for (var i = 0; i < s.length; i += 4) {
    groups.add(s.substring(i, i + 4 > s.length ? s.length : i + 4));
  }
  return groups.join('-');
}

bool operatorAuthEnabled() {
  return bind.mainGetOptionSync(key: kOptionOperatorAuthMode).isNotEmpty;
}

/// Returns `[pk, name]`, or null when the code is not a valid request code.
List<String>? _parseRequestCode(String code) {
  final parts = code.trim().split('.');
  if (parts.length != 3 || parts[0] != _kRequestCodePrefix) return null;
  try {
    final pk = base64Url.decode(base64Url.normalize(parts[1]));
    if (pk.length != 32) return null;
    final name = utf8.decode(base64Url.decode(base64Url.normalize(parts[2])));
    return [parts[1].replaceAll('=', ''), name];
  } catch (_) {
    return null;
  }
}

List<Map<String, dynamic>> _loadOperators() {
  final v = bind.mainGetOptionSync(key: kOptionOperatorKeys);
  if (v.trim().isEmpty) return [];
  try {
    return (jsonDecode(v) as List)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  } catch (_) {
    return [];
  }
}

/// Operator side: this computer's key and the request code to send.
void showOperatorKeyDialog() {
  var fingerprint = bind.mainGetOperatorKeyFingerprint();
  var code = '';
  var msg = '';
  gFFI.dialogManager.show((setState, close, context) {
    return CustomAlertDialog(
      title: Text(translate('Operator key')),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(translate('operator_key_tip')),
          const SizedBox(height: 12.0),
          SelectableText(fingerprint.isEmpty
              ? translate('No key on this computer')
              : '${translate('Fingerprint')}: $fingerprint'),
          if (code.isNotEmpty) ...[
            const SizedBox(height: 8.0),
            SelectableText(code, style: const TextStyle(fontSize: 12)),
          ],
          if (msg.isNotEmpty) ...[
            const SizedBox(height: 8.0),
            Text(msg, style: const TextStyle(color: Colors.red)),
          ],
        ],
      ),
      actions: [
        dialogButton('Close', onPressed: close, isOutline: true),
        dialogButton('Copy request code', onPressed: () async {
          final c = await bind.mainGetOperatorRequestCode();
          if (c.isEmpty) {
            setState(() => msg = translate('Failed to create the operator key'));
            return;
          }
          await Clipboard.setData(ClipboardData(text: c));
          showToast(translate('Copied'));
          setState(() {
            code = c;
            msg = '';
            fingerprint = bind.mainGetOperatorKeyFingerprint();
          });
        }),
      ],
      onCancel: close,
    );
  });
}

/// Controlled side: login method and the list of accepted operators.
void changeOperatorKeys({Function()? callback}) async {
  var mode = await bind.mainGetOption(key: kOptionOperatorAuthMode);
  if (!_kModes.contains(mode)) mode = '';
  final operators = _loadOperators();
  var tunnelKeyOnly =
      await bind.mainGetOption(key: kOptionTunnelKeyOnly) == 'Y';
  final codeController = TextEditingController();
  final nameController = TextEditingController();
  final expiresController = TextEditingController();
  var msg = '';
  final dateRe = RegExp(r'^\d{4}-\d{2}-\d{2}$');
  final isOptFixed = isOptionFixed(kOptionOperatorKeys) ||
      isOptionFixed(kOptionOperatorAuthMode) ||
      isOptionFixed(kOptionTunnelKeyOnly);

  gFFI.dialogManager.show((setState, close, context) {
    addOperator() {
      final parsed = _parseRequestCode(codeController.text);
      if (parsed == null) {
        setState(() => msg = translate('Invalid request code'));
        return;
      }
      final expires = expiresController.text.trim();
      if (expires.isNotEmpty && !dateRe.hasMatch(expires)) {
        setState(() => msg = translate('Expiry date (YYYY-MM-DD, optional)'));
        return;
      }
      final name = nameController.text.trim().isEmpty
          ? parsed[1]
          : nameController.text.trim();
      setState(() {
        operators.removeWhere((e) => e['pk'] == parsed[0]);
        operators.add(
            {'name': name, 'pk': parsed[0], 'expires': expires, 'enabled': true});
        codeController.clear();
        nameController.clear();
        expiresController.clear();
        msg = '';
      });
    }

    return CustomAlertDialog(
      title: Text(translate('Operator keys')),
      content: SizedBox(
        width: 520,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(translate('operator_keys_tip')),
            const SizedBox(height: 12.0),
            Text(translate('Login method')),
            // Inline choices: a popup list opens behind this overlay dialog.
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: List.generate(
                  _kModes.length,
                  (i) => ChoiceChip(
                        label: Text(translate(_kModeLabels[i])),
                        selected: mode == _kModes[i],
                        onSelected: isOptFixed
                            ? null
                            : (_) => setState(() => mode = _kModes[i]),
                      )),
            ),
            Row(children: [
              Checkbox(
                  value: tunnelKeyOnly,
                  onChanged: isOptFixed
                      ? null
                      : (v) => setState(() => tunnelKeyOnly = v ?? false)),
              Expanded(child: Text(translate('tunnel_key_only_tip'))),
            ]),
            const SizedBox(height: 8.0),
            if (operators.isEmpty) Text(translate('No operators yet')),
            ...operators.map((e) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [Row(children: [
                  Checkbox(
                      value: e['enabled'] != false,
                      onChanged: isOptFixed
                          ? null
                          : (v) => setState(() => e['enabled'] = v ?? false)),
                  Expanded(
                    child: Text(
                        '${e['name']}  ·  ${operatorKeyFingerprint('${e['pk']}')}'
                        '${(e['expires'] ?? '').toString().isEmpty ? '' : '  ·  ${e['expires']}'}'),
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline),
                    tooltip: translate('Delete'),
                    onPressed: isOptFixed
                        ? null
                        : () => setState(() => operators.remove(e)),
                  ),
                ]),
                  Padding(
                    padding: const EdgeInsets.only(left: 40, bottom: 4),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: _kPerms
                          .map((p) => FilterChip(
                                label: Text(translate(p[1])),
                                selected: e[p[0]] != false,
                                onSelected: isOptFixed
                                    ? null
                                    : (v) => setState(() => e[p[0]] = v),
                              ))
                          .toList(),
                    ),
                  ),
                ])),
            if (!isOptFixed) ...[
              const Divider(),
              Text(translate('Add operator')),
              TextField(
                controller: codeController,
                decoration:
                    InputDecoration(labelText: translate('Request code')),
              ).workaroundFreezeLinuxMint(),
              Row(children: [
                Expanded(
                  child: TextField(
                    controller: nameController,
                    decoration: InputDecoration(labelText: translate('Name')),
                  ).workaroundFreezeLinuxMint(),
                ),
                const SizedBox(width: 8.0),
                Expanded(
                  child: TextField(
                    controller: expiresController,
                    decoration: InputDecoration(
                        labelText:
                            translate('Expiry date (YYYY-MM-DD, optional)')),
                  ).workaroundFreezeLinuxMint(),
                ),
                const SizedBox(width: 8.0),
                dialogButton('Add', onPressed: addOperator),
              ]),
            ],
            if (msg.isNotEmpty) ...[
              const SizedBox(height: 8.0),
              Text(msg, style: const TextStyle(color: Colors.red)),
            ],
          ],
        ),
      ),
      actions: [
        dialogButton('Cancel', onPressed: close, isOutline: true),
        if (!isOptFixed)
          dialogButton('OK', onPressed: () async {
            await bind.mainSetOption(
                key: kOptionOperatorKeys,
                value: operators.isEmpty ? '' : jsonEncode(operators));
            await bind.mainSetOption(key: kOptionOperatorAuthMode, value: mode);
            await bind.mainSetOption(
                key: kOptionTunnelKeyOnly, value: tunnelKeyOnly ? 'Y' : '');
            callback?.call();
            close();
          }),
      ],
      onCancel: close,
    );
  });
}
