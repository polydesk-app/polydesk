import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../models/platform_model.dart';

/// PolyDesk: local device labels. Each device keeps its labels in its own
/// config ("polydesk-tags", comma separated); the list of all labels lives in
/// a local option so the Devices page can show filter chips.
const String kPolyDeskPeerTags = 'polydesk-tags';
const String kPolyDeskTagList = 'polydesk-tag-list';

/// Selected label filter on the Devices page; empty means all devices.
final polyDeskTagFilter = ''.obs;

/// Bumped whenever the label list changes, to rebuild the chips.
final polyDeskTagsVersion = 0.obs;

List<String> _split(String s) => s
    .split(',')
    .map((e) => e.trim())
    .where((e) => e.isNotEmpty)
    .toSet()
    .toList();

List<String> polyDeskPeerTags(String id) =>
    _split(bind.mainGetPeerOptionSync(id: id, key: kPolyDeskPeerTags));

List<String> polyDeskAllTags() =>
    _split(bind.mainGetLocalOption(key: kPolyDeskTagList))..sort();

bool polyDeskPeerHasTag(String id, String tag) =>
    tag.isEmpty || polyDeskPeerTags(id).contains(tag);

Future<void> polyDeskSetPeerTags(String id, List<String> tags) async {
  await bind.mainSetPeerOption(
      id: id, key: kPolyDeskPeerTags, value: tags.join(','));
  final all = {...polyDeskAllTags(), ...tags}.toList();
  await bind.mainSetLocalOption(key: kPolyDeskTagList, value: all.join(','));
  polyDeskTagsVersion.value++;
}

/// Dialog to edit a device's labels (comma separated).
void polyDeskEditTagsDialog(String id, VoidCallback onDone) {
  final ctrl = TextEditingController(text: polyDeskPeerTags(id).join(', '));
  gFFI.dialogManager.show((setState, close, context) {
    submit() async {
      await polyDeskSetPeerTags(id, _split(ctrl.text));
      close();
      onDone();
    }

    final known = polyDeskAllTags();
    return CustomAlertDialog(
      title: Text(translate('Labels')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: ctrl,
            autofocus: true,
            decoration: InputDecoration(
                hintText: translate('polydesk_labels_hint')),
            onSubmitted: (_) => submit(),
          ),
          if (known.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: known
                  .map((t) => ActionChip(
                        label: Text(t),
                        onPressed: () {
                          final cur = _split(ctrl.text);
                          if (!cur.contains(t)) cur.add(t);
                          ctrl.text = cur.join(', ');
                        },
                      ))
                  .toList(),
            ),
          ],
        ],
      ),
      actions: [
        dialogButton('Cancel', onPressed: close, isOutline: true),
        dialogButton('OK', onPressed: submit),
      ],
      onSubmit: submit,
      onCancel: close,
    );
  });
}

/// Filter chips for the Devices page: "All" plus every known label.
class PolyDeskTagFilterBar extends StatelessWidget {
  const PolyDeskTagFilterBar({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      polyDeskTagsVersion.value;
      final tags = polyDeskAllTags();
      if (tags.isEmpty) return const SizedBox.shrink();
      if (polyDeskTagFilter.value.isNotEmpty &&
          !tags.contains(polyDeskTagFilter.value)) {
        polyDeskTagFilter.value = '';
      }
      Widget chip(String label, String value) => ChoiceChip(
            label: Text(label),
            selected: polyDeskTagFilter.value == value,
            selectedColor: const Color(0xFFCCFBF1),
            onSelected: (_) => polyDeskTagFilter.value = value,
          );
      return Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          chip(translate('All'), ''),
          for (final t in tags) chip(t, t),
        ],
      ).marginOnly(bottom: 10);
    });
  }
}
