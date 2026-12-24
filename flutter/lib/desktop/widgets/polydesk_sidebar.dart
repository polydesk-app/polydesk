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

/// Choice button with explicit colors: the theme's grey hover layer hid the
/// selection of Material chips.
class PolyDeskChoice extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const PolyDeskChoice(
      {Key? key,
      required this.label,
      required this.selected,
      required this.onTap})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    final shape = StadiumBorder(
        side: BorderSide(
            color: selected ? kPdTeal : const Color(0xFFCBD5E1), width: 1.5));
    return Material(
      color: selected ? const Color(0xFFCCFBF1) : Theme.of(context).cardColor,
      shape: shape,
      child: InkWell(
        customBorder: shape,
        hoverColor: const Color(0x1A0D9488),
        splashColor: const Color(0x330D9488),
        highlightColor: Colors.transparent,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Text(label,
              style: TextStyle(
                  fontSize: 13,
                  color: selected ? const Color(0xFF115E59) : null,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.normal)),
        ),
      ),
    );
  }
}

class PolyDeskSidebarItem {
  final IconData icon;
  final String label;
  // When set, the item runs this instead of becoming the selected section.
  final VoidCallback? onTap;
  const PolyDeskSidebarItem(this.icon, this.label, {this.onTap});
}

/// Left navigation of the main window.
class PolyDeskSidebar extends StatelessWidget {
  final RxInt selected;
  final List<PolyDeskSidebarItem> items;
  // Install and update cards, shown at the bottom.
  final Widget? aboveSettings;

  const PolyDeskSidebar(
      {Key? key,
      required this.selected,
      required this.items,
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
            Obx(() => _tile(
                items[i].icon,
                translate(items[i].label),
                // Obx needs the observable read on every build.
                selected.value == i && items[i].onTap == null,
                items[i].onTap ?? () => selected.value = i)),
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
    final state = bind.mainGetOperatorKeyState();
    if (state.isEmpty) return const SizedBox.shrink();
    final ok = state == 'ok';
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: kPdNavy2, borderRadius: BorderRadius.circular(10)),
      child: Row(children: [
        Icon(Icons.key_outlined,
            size: 14, color: ok ? kPdTealLight : const Color(0xFFF87171)),
        const SizedBox(width: 8),
        Expanded(
          child: Text('${translate('Operator key')}: ',
              style: const TextStyle(fontSize: 12, color: kPdNavText),
              overflow: TextOverflow.ellipsis),
        ),
        Text(ok ? 'OK' : 'Error',
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: ok ? const Color(0xFF34D399) : const Color(0xFFF87171))),
      ]),
    );
  }
}
