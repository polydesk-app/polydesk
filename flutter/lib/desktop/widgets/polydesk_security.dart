import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/operator_keys.dart';
import 'package:flutter_hbb/desktop/widgets/polydesk_sidebar.dart';
import 'package:flutter_hbb/models/platform_model.dart';

/// Top of Settings → Security (design variant A): sign-in method, operators
/// with keys, this computer's key and network access. Changes save at once.
class PolyDeskSecuritySection extends StatefulWidget {
  final bool enabled;
  final double cardWidth;
  const PolyDeskSecuritySection(
      {Key? key, required this.enabled, required this.cardWidth})
      : super(key: key);

  @override
  State<PolyDeskSecuritySection> createState() =>
      _PolyDeskSecuritySectionState();
}

class _PolyDeskSecuritySectionState extends State<PolyDeskSecuritySection> {
  late String mode;
  late List<Map<String, dynamic>> operators;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    mode = bind.mainGetOptionSync(key: kOptionOperatorAuthMode);
    if (!kOperatorAuthModes.contains(mode)) mode = '';
    operators = loadOperatorList();
  }

  bool get _keysEditable =>
      widget.enabled &&
      !isOptionFixed(kOptionOperatorKeys) &&
      !isOptionFixed(kOptionOperatorAuthMode);

  Future<void> _saveOperators() => bind.mainSetOption(
      key: kOptionOperatorKeys,
      value: operators.isEmpty ? '' : jsonEncode(operators));

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
      width: widget.cardWidth,
      // Same inset as the settings page cards, so the columns line up.
      padding: const EdgeInsets.only(left: 15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _card(context, 'Sign-in to this computer', [
            Text(translate('Login method'),
                style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: List.generate(
                  kOperatorAuthModes.length,
                  (i) => PolyDeskChoice(
                        label: translate(kOperatorAuthModeLabels[i]),
                        selected: mode == kOperatorAuthModes[i],
                        onTap: () async {
                          if (!_keysEditable) return;
                          setState(() => mode = kOperatorAuthModes[i]);
                          await bind.mainSetOption(
                              key: kOptionOperatorAuthMode, value: mode);
                        },
                      )),
            ),
          ]),
          _card(context, 'Operators with keys', [
            if (operators.isEmpty) Text(translate('No operators yet')),
            for (final e in operators) _operatorRow(context, e),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                icon: const Icon(Icons.add, size: 18),
                label: Text(translate('Add by request code')),
                onPressed: _keysEditable ? _showAddOperator : null,
              ),
            ),
          ]),
          _card(context, "This computer's key", [_thisKey(context)]),
        ],
      ),
    ),
    );
  }

  Widget _card(BuildContext context, String title, List<Widget> children) {
    return Container(
      margin: const EdgeInsets.only(top: 15),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(14),
        boxShadow: const [BoxShadow(color: Color(0x140F172A), blurRadius: 3)],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(translate(title),
              style:
                  const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    );
  }

  Widget _operatorRow(BuildContext context, Map<String, dynamic> e) {
    final expires = '${e['expires'] ?? ''}';
    final on = e['enabled'] != false;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: const Color(0xFFE2E8F0)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const Icon(Icons.key_outlined, size: 18, color: kPdTeal),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${e['name'] ?? ''}',
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text(
                      '${translate('Fingerprint')}: ${operatorKeyFingerprint('${e['pk'] ?? ''}')}'
                      ' · ${expires.isEmpty ? translate('No expiry') : '${translate('Expires')} $expires'}',
                      style: Theme.of(context).textTheme.bodySmall),
                ],
              ),
            ),
            Switch(
              value: on,
              onChanged: _keysEditable
                  ? (v) async {
                      setState(() => e['enabled'] = v);
                      await _saveOperators();
                    }
                  : null,
            ),
            IconButton(
              tooltip: translate('Delete'),
              icon: const Icon(Icons.delete_outline),
              onPressed: _keysEditable
                  ? () async {
                      setState(() => operators.remove(e));
                      await _saveOperators();
                    }
                  : null,
            ),
          ]),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: kOperatorPerms
                .map((p) {
                  final optIn = kOperatorOptInPerms.contains(p[0]);
                  final on = optIn ? e[p[0]] == true : e[p[0]] != false;
                  return PolyDeskChoice(
                    label: translate(p[1]),
                    selected: on,
                    onTap: () async {
                      if (!_keysEditable) return;
                      setState(() => e[p[0]] = !on);
                      await _saveOperators();
                    },
                  );
                })
                .toList(),
          ),
        ],
      ),
    );
  }

  Widget _thisKey(BuildContext context) {
    final state = bind.mainGetOperatorKeyState();
    final fp = bind.mainGetOperatorKeyFingerprint();
    final ok = state == 'ok';
    return Row(children: [
      Icon(Icons.vpn_key_outlined,
          color: state.isEmpty
              ? null
              : (ok ? const Color(0xFF10B981) : const Color(0xFFDC2626))),
      const SizedBox(width: 10),
      Expanded(
        child: Text(state.isEmpty
            ? translate('No key on this computer')
            : ok
                ? '${translate('Fingerprint')}: $fp'
                : '${translate('Operator key')}: Error'),
      ),
      ElevatedButton(
        style: ElevatedButton.styleFrom(
            backgroundColor: kPdTeal, foregroundColor: Colors.white),
        onPressed: () async {
          final c = await bind.mainGetOperatorRequestCode();
          if (c.isEmpty) {
            showToast(translate('Failed to create the operator key'));
            return;
          }
          await Clipboard.setData(ClipboardData(text: c));
          showToast(translate('Copied'));
          if (mounted) setState(() {});
        },
        child: Text(translate('Copy request code')),
      ),
    ]);
  }

  void _showAddOperator() {
    final codeCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    final expiresCtrl = TextEditingController();
    final perms = {
      for (final p in kOperatorPerms) p[0]: !kOperatorOptInPerms.contains(p[0])
    };
    final dateRe = RegExp(r'^\d{4}-\d{2}-\d{2}$');
    List<String>? parsed;
    var msg = '';
    gFFI.dialogManager.show((setState, close, context) {
      void add() async {
        if (parsed == null) {
          setState(() => msg = translate('Invalid request code'));
          return;
        }
        final exp = expiresCtrl.text.trim();
        if (exp.isNotEmpty && !dateRe.hasMatch(exp)) {
          setState(() => msg = translate('Expiry date (YYYY-MM-DD, optional)'));
          return;
        }
        final name =
            nameCtrl.text.trim().isEmpty ? parsed![1] : nameCtrl.text.trim();
        operators.removeWhere((e) => e['pk'] == parsed![0]);
        operators.add({
          'name': name,
          'pk': parsed![0],
          'expires': exp,
          'enabled': true,
          ...perms,
        });
        await _saveOperators();
        if (mounted) this.setState(() {});
        close();
      }

      return CustomAlertDialog(
        title: Text(translate('Add operator')),
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: codeCtrl,
                maxLines: 3,
                minLines: 1,
                decoration: InputDecoration(labelText: translate('Request code')),
                onChanged: (v) => setState(() {
                  parsed = parseOperatorRequestCode(v);
                  if (parsed != null && nameCtrl.text.trim().isEmpty) {
                    nameCtrl.text = parsed![1];
                  }
                  msg = '';
                }),
              ),
              const SizedBox(height: 6),
              if (codeCtrl.text.trim().isNotEmpty)
                Text(
                    parsed == null
                        ? translate('Invalid request code')
                        : '${translate('Fingerprint')}: ${operatorKeyFingerprint(parsed![0])}',
                    style: TextStyle(
                        color: parsed == null
                            ? const Color(0xFFDC2626)
                            : const Color(0xFF059669))),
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
                          onTap: () =>
                              setState(() => perms[p[0]] = !(perms[p[0]] ?? true)),
                        ))
                    .toList(),
              ),
              if (msg.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(msg, style: const TextStyle(color: Color(0xFFDC2626))),
              ],
            ],
          ),
        ),
        actions: [
          dialogButton('Cancel', onPressed: close, isOutline: true),
          dialogButton('Add', onPressed: add),
        ],
        onSubmit: add,
        onCancel: close,
      );
    });
  }
}

/// Settings → Tunnels: access to this computer's network for operator keys.
class PolyDeskTunnelSettings extends StatefulWidget {
  final bool enabled;
  final double cardWidth;
  const PolyDeskTunnelSettings(
      {Key? key, required this.enabled, required this.cardWidth})
      : super(key: key);

  @override
  State<PolyDeskTunnelSettings> createState() => _PolyDeskTunnelSettingsState();
}

class _PolyDeskTunnelSettingsState extends State<PolyDeskTunnelSettings> {
  bool tunnels = option2bool(
      kOptionEnableTunnel, bind.mainGetOptionSync(key: kOptionEnableTunnel));

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        width: widget.cardWidth - 15,
        margin: const EdgeInsets.only(top: 15, left: 15),
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: Theme.of(context).cardColor,
          borderRadius: BorderRadius.circular(14),
          boxShadow: const [BoxShadow(color: Color(0x140F172A), blurRadius: 3)],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(translate('Network access through this computer'),
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            Row(children: [
              Switch(
                value: tunnels,
                onChanged: !widget.enabled || isOptionFixed(kOptionEnableTunnel)
                    ? null
                    : (v) async {
                        setState(() => tunnels = v);
                        await bind.mainSetOption(
                            key: kOptionEnableTunnel,
                            value: bool2option(kOptionEnableTunnel, v));
                      },
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(translate('Allow tunnels'))),
            ]),
            Text(translate('tunnels_by_key_tip'),
                style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      ),
    );
  }
}

/// Settings → Tunnels: the read-only local API of this computer (No. 33).
class PolyDeskApiSettings extends StatefulWidget {
  final bool enabled;
  final double cardWidth;
  const PolyDeskApiSettings(
      {Key? key, required this.enabled, required this.cardWidth})
      : super(key: key);

  @override
  State<PolyDeskApiSettings> createState() => _PolyDeskApiSettingsState();
}

class _PolyDeskApiSettingsState extends State<PolyDeskApiSettings> {
  static const _kEnabled = 'polydesk-api';
  static const _kPort = 'polydesk-api-port';
  static const _kAiTerminal = 'polydesk-ai-terminal';
  bool on = bind.mainGetLocalOption(key: _kEnabled) == 'Y';
  bool aiTerminal = bind.mainGetLocalOption(key: _kAiTerminal) == 'Y';
  late final portCtrl = TextEditingController(
      text: bind.mainGetLocalOption(key: _kPort).isEmpty
          ? '21190'
          : bind.mainGetLocalOption(key: _kPort));
  String token = '';
  bool showToken = false;

  @override
  void initState() {
    super.initState();
    if (on) token = bind.mainPolydeskApiToken(renew: false);
  }

  @override
  void dispose() {
    portCtrl.dispose();
    super.dispose();
  }

  Future<void> _apply() async {
    final port = int.tryParse(portCtrl.text.trim());
    if (port != null && port > 0 && port < 65536) {
      await bind.mainSetLocalOption(key: _kPort, value: '$port');
    }
    await bind.mainSetLocalOption(key: _kEnabled, value: on ? 'Y' : '');
    if (on && token.isEmpty) token = bind.mainPolydeskApiToken(renew: false);
    await bind.mainPolydeskApiApply();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    return Center(
      child: Container(
        width: widget.cardWidth - 15,
        margin: const EdgeInsets.only(top: 15, left: 15),
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: Theme.of(context).cardColor,
          borderRadius: BorderRadius.circular(14),
          boxShadow: const [BoxShadow(color: Color(0x140F172A), blurRadius: 3)],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(translate('Local API'),
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            Row(children: [
              Switch(
                value: on,
                onChanged: !widget.enabled
                    ? null
                    : (v) {
                        on = v;
                        _apply();
                      },
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(translate('Enable local API'))),
              SizedBox(
                width: 90,
                child: TextField(
                  controller: portCtrl,
                  enabled: widget.enabled,
                  decoration: InputDecoration(
                      isDense: true, labelText: translate('Port')),
                  onSubmitted: (_) => _apply(),
                ),
              ),
            ]),
            Text(translate('polydesk_api_tip'), style: small),
            if (on) ...[
              const SizedBox(height: 8),
              Row(children: [
                Switch(
                  value: aiTerminal,
                  onChanged: !widget.enabled
                      ? null
                      : (v) async {
                          await bind.mainSetLocalOption(
                              key: _kAiTerminal, value: v ? 'Y' : '');
                          setState(() => aiTerminal = v);
                        },
                ),
                const SizedBox(width: 8),
                Expanded(
                    child: Text(translate(
                        'Allow the AI assistant to ask for a terminal'))),
              ]),
              Text(translate('polydesk_ai_terminal_tip'), style: small),
            ],
            if (on && isWindows) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                icon: const Icon(Icons.smart_toy_outlined, size: 18),
                label: Text(translate('Connect to Claude Desktop')),
                onPressed: !widget.enabled
                    ? null
                    : () async {
                        final r = await bind.mainPolydeskMcpConnect();
                        showToast(r.startsWith('error: ')
                            ? translate('polydesk_mcp_failed')
                                .replaceAll('{}', r.substring(7))
                            : translate('polydesk_mcp_connected')
                                .replaceAll('{}', r));
                      },
              ),
            ],
            if (on && token.isNotEmpty) ...[
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  child: SelectableText(
                      '${translate('Token')}: ${showToken ? token : '••••••••'}'),
                ),
                IconButton(
                  tooltip: translate(showToken ? 'Hide' : 'Show'),
                  icon: Icon(showToken
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined),
                  onPressed: () => setState(() => showToken = !showToken),
                ),
                IconButton(
                  tooltip: translate('Copy'),
                  icon: const Icon(Icons.copy),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: token));
                    showToast(translate('Copied'));
                  },
                ),
                IconButton(
                  tooltip: translate('New token'),
                  icon: const Icon(Icons.refresh),
                  onPressed: !widget.enabled
                      ? null
                      : () => setState(() =>
                          token = bind.mainPolydeskApiToken(renew: true)),
                ),
              ]),
            ],
          ],
        ),
      ),
    );
  }
}

/// Settings → General: debug mode and the report for support (No. 50).
class PolyDeskDebugSettings extends StatefulWidget {
  final double cardWidth;
  const PolyDeskDebugSettings({Key? key, required this.cardWidth})
      : super(key: key);

  @override
  State<PolyDeskDebugSettings> createState() => _PolyDeskDebugSettingsState();
}

class _PolyDeskDebugSettingsState extends State<PolyDeskDebugSettings> {
  static const _kDebug = 'polydesk-debug';
  bool on = bind.mainGetLocalOption(key: _kDebug) == 'Y';
  bool busy = false;

  Future<void> _report() async {
    setState(() => busy = true);
    final r = await bind.mainPolydeskDebugReport();
    if (!mounted) return;
    setState(() => busy = false);
    if (r.startsWith('error:')) {
      showToast(translate('polydesk_report_failed')
          .replaceAll('{}', r.substring(6).trim()));
    } else {
      showToast(translate('polydesk_report_saved').replaceAll('{}', r));
    }
  }

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    return Center(
      child: Container(
        width: widget.cardWidth - 15,
        margin: const EdgeInsets.only(top: 15, left: 15),
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: Theme.of(context).cardColor,
          borderRadius: BorderRadius.circular(14),
          boxShadow: const [BoxShadow(color: Color(0x140F172A), blurRadius: 3)],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(translate('Debug mode'),
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            Row(children: [
              Switch(
                value: on,
                onChanged: (v) async {
                  setState(() => on = v);
                  await bind.mainSetLocalOption(
                      key: _kDebug, value: v ? 'Y' : '');
                },
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(translate('Enable'))),
              ElevatedButton(
                onPressed: busy ? null : _report,
                child: Text(translate('Collect report')),
              ),
            ]),
            Text(translate('polydesk_debug_tip'), style: small),
          ],
        ),
      ),
    );
  }
}
