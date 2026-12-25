import 'dart:convert';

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
  ['terminal_admin', 'Terminal (Run as administrator)'],
];
// Permissions that are off unless granted (missing means not allowed).
const kOperatorOptInPerms = {'terminal_admin'};

/// Same grouping as the Rust side, so both computers show the same text.
String operatorKeyFingerprint(String pk) {
  final s = pk.length > 16 ? pk.substring(0, 16) : pk;
  final groups = <String>[];
  for (var i = 0; i < s.length; i += 4) {
    groups.add(s.substring(i, i + 4 > s.length ? s.length : i + 4));
  }
  return groups.join('-');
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

List<String>? parseOperatorRequestCode(String code) => _parseRequestCode(code);

List<Map<String, dynamic>> loadOperatorList() => _loadOperators();

const kOperatorAuthModes = _kModes;
const kOperatorAuthModeLabels = _kModeLabels;
const kOperatorPerms = _kPerms;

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
