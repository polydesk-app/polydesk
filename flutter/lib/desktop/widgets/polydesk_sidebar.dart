import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/platform_model.dart';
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
    if (fp.isEmpty) return const SizedBox.shrink();
    final shortFp = '${fp.split('-').take(2).join('-')}-…';
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: kPdNavy2, borderRadius: BorderRadius.circular(10)),
      child: Row(children: [
        const Icon(Icons.key_outlined, size: 14, color: kPdTealLight),
        const SizedBox(width: 8),
        Expanded(
          child: Text('${translate('Operator key')}: $shortFp',
              style: const TextStyle(fontSize: 12, color: kPdNavText),
              overflow: TextOverflow.ellipsis),
        ),
      ]),
    );
  }
}
