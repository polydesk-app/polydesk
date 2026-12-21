import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/remote_toolbar.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';

/// On the first remote frame, size the session window to the remote screen.
/// When the remote screen does not fit this monitor, maximize the window and
/// scale the image to it instead of showing scroll bars.
Future<void> autoFitSessionWindow(String id, FFI ffi) async {
  if (!isDesktop) return;
  // Let the canvas take the first frame's size first.
  await Future.delayed(const Duration(milliseconds: 500));
  if (RemoteCountState.find().value != 1) return;
  final adjustor = ScreenAdjustor(id: id, ffi: ffi, cbExitFullscreen: () {});
  if (adjustor.isFullscreen) return;
  if (await adjustor.isWindowMaximized() != false) return;
  final viewStyle =
      await bind.sessionGetViewStyle(sessionId: ffi.sessionId) ?? '';
  if (viewStyle != kRemoteViewStyleOriginal) return;
  if (await adjustor.isWindowCanBeAdjusted()) {
    await adjustor.doAdjustWindow();
    return;
  }
  await bind.sessionSetViewStyle(
      sessionId: ffi.sessionId, value: kRemoteViewStyleAdaptive);
  ffi.canvasModel.updateViewStyle();
  try {
    await WindowController.fromWindowId(stateGlobal.windowId).maximize();
    stateGlobal.setMaximized(true);
  } catch (_) {}
}
