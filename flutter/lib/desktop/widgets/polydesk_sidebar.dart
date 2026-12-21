import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';

// PolyDesk main window colors (design variant A).
const kPdNavy = Color(0xFF0F172A);
const kPdNavy2 = Color(0xFF1E293B);
const kPdTeal = Color(0xFF0D9488);
const kPdTealLight = Color(0xFF2DD4BF);
const kPdNavActive = Color(0xFF134E4A);
const kPdNavText = Color(0xFFCBD5E1);
const kPdWhite = Color(0xFFF8FAFC);
const kPdMuted = Color(0xFF94A3B8);

/// Status dot color and text for the rendezvous service state.
(Color, String) polyDeskServiceStatus() {
  switch (stateGlobal.svcStatus.value) {
    case SvcStatus.ready:
      return (const Color(0xFF34D399), translate('Ready'));
    case SvcStatus.connecting:
      return (const Color(0xFFFBBF24), translate('connecting_status'));
    case SvcStatus.notReady:
      return (const Color(0xFFF87171), translate('not_ready_status'));
  }
}

class PolyDeskSidebarItem {
  final IconData icon;
  final String label;
  const PolyDeskSidebarItem(this.icon, this.label);
}

/// Left navigation of the main window.
class PolyDeskSidebar extends StatelessWidget {
  final RxInt selected;
  final List<PolyDeskSidebarItem> items;
  final VoidCallback? onSettings;
  // Install and update cards, shown above Settings.
  final Widget? aboveSettings;

  const PolyDeskSidebar(
      {Key? key,
      required this.selected,
      required this.items,
      this.onSettings,
      this.aboveSettings})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 220,
      color: kPdNavy,
      padding: const EdgeInsets.fromLTRB(14, 20, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 20),
            child: Row(children: [
              const Icon(Icons.desktop_windows_outlined,
                  color: kPdTealLight, size: 26),
              const SizedBox(width: 10),
              Text(kPolyDeskDisplayName,
                  style: const TextStyle(
                      color: kPdWhite,
                      fontSize: 20,
                      fontWeight: FontWeight.w800)),
            ]),
          ),
          for (var i = 0; i < items.length; i++)
            Obx(() => _tile(items[i].icon, translate(items[i].label),
                selected.value == i, () => selected.value = i)),
          Expanded(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: SingleChildScrollView(
                  child: Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: aboveSettings ?? const SizedBox.shrink(),
              )),
            ),
          ),
          if (onSettings != null)
            _tile(Icons.settings_outlined, translate('Settings'), false,
                onSettings!),
          const SizedBox(height: 10),
          _statusBox(),
        ],
      ),
    );
  }

  Widget _tile(IconData icon, String label, bool active, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: active ? kPdNavActive : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            child: Row(children: [
              Icon(icon, size: 18, color: active ? kPdWhite : kPdNavText),
              const SizedBox(width: 12),
              Expanded(
                child: Text(label,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 14,
                        color: active ? kPdWhite : kPdNavText,
                        fontWeight:
                            active ? FontWeight.w600 : FontWeight.normal)),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _statusBox() {
    final fp = bind.mainGetOperatorKeyFingerprint();
    final shortFp = fp.isEmpty ? '' : '${fp.split('-').take(2).join('-')}-…';
    const style = TextStyle(fontSize: 12, color: kPdNavText, height: 1.6);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: kPdNavy2, borderRadius: BorderRadius.circular(10)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Obx(() {
            final (color, text) = polyDeskServiceStatus();
            return Row(children: [
              Container(
                  width: 8,
                  height: 8,
                  decoration:
                      BoxDecoration(color: color, shape: BoxShape.circle)),
              const SizedBox(width: 8),
              Expanded(
                  child: Text(text,
                      style: style, overflow: TextOverflow.ellipsis)),
            ]);
          }),
          if (shortFp.isNotEmpty)
            Row(children: [
              const Icon(Icons.key_outlined, size: 14, color: kPdTealLight),
              const SizedBox(width: 8),
              Expanded(
                child: Text('${translate('Operator key')}: $shortFp',
                    style: style, overflow: TextOverflow.ellipsis),
              ),
            ]),
        ],
      ),
    );
  }
}
