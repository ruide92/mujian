import 'dart:async';
import 'dart:io' show Platform, exit;

import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import '../i18n/strings.g.dart';
import '../utils/app_logger.dart';
import '../utils/platform_detector.dart';
import 'app_exit_service.dart';

/// Desktop system-tray presence: icon, context menu, and the "close hides
/// instead of quits" behaviour.
///
/// The tray is app-scoped, not screen-scoped: [MainScreen] can be rebuilt when
/// the active profile changes, and a tray icon that died with it would blink
/// out of the notification area. [ensureInitialized] is therefore idempotent
/// and nothing disposes the icon except an explicit quit.
///
/// Uses tray_manager's platform-channel build (0.5.3). The 0.7+ releases moved
/// the per-platform plugin code into a `nativeapi` C++ core, whose build hook
/// compiles outside CMake and therefore never sees the Windows SDK include
/// directories here — it fails on `windows.h`. 0.5.3 registers as an ordinary
/// CMake plugin and inherits the project's toolchain.
class DesktopTrayService with TrayListener {
  DesktopTrayService._();

  static final DesktopTrayService instance = DesktopTrayService._();

  /// Flutter asset key. tray_manager prepends `<exe>/data/flutter_assets/`.
  /// Must be `.ico`: the Windows side loads it with `LoadImage`, which cannot
  /// read a PNG.
  static const String _iconAsset = 'assets/tray_icon.ico';

  static const String _showKey = 'tray.show';
  static const String _exitKey = 'tray.exit';

  bool _initialized = false;
  bool _quitting = false;
  Completer<void>? _quitCompleter;

  /// True once the icon exists; [MainScreen] only reroutes window close into
  /// the tray when there is actually a tray to restore from.
  bool get isAvailable => _initialized;

  /// True from the moment the tray's Quit item is chosen. Window close events
  /// during shutdown must fall through to the real exit instead of hiding the
  /// window again.
  bool get isQuitting => _quitting;

  /// Creates the tray icon and menu. Safe to call repeatedly; the second call
  /// returns immediately.
  Future<void> ensureInitialized() async {
    if (_initialized || _quitting) return;
    if (!PlatformDetector.isDesktopOS()) return;
    // tray_manager compiles for Windows/Linux/macOS only, and macOS desktop
    // already exposes the same actions through its menu bar.
    if (!Platform.isWindows && !Platform.isLinux) return;

    try {
      await trayManager.setIcon(_iconAsset);
      await trayManager.setToolTip(t.app.title);
      await trayManager.setContextMenu(
        Menu(
          items: [
            MenuItem(key: _showKey, label: t.startup.trayShowWindow),
            MenuItem.separator(),
            MenuItem(key: _exitKey, label: t.startup.trayExit),
          ],
        ),
      );
      trayManager.addListener(this);
      _initialized = true;
      appLogger.i('Desktop tray icon created');
    } catch (e, st) {
      // A tray that failed to appear must not take the window down with it:
      // close then keeps its original quit semantics.
      appLogger.w('Desktop tray unavailable; close will quit', error: e, stackTrace: st);
    }
  }

  /// Hides the window to the tray. Returns false when the tray is not there,
  /// so the caller can fall back to quitting.
  Future<bool> hideToTray() async {
    if (!_initialized) return false;
    try {
      await windowManager.hide();
      return true;
    } catch (e, st) {
      appLogger.w('Hiding to tray failed', error: e, stackTrace: st);
      return false;
    }
  }

  /// Restores and focuses the main window.
  Future<void> showWindow() async {
    try {
      if (await windowManager.isMinimized()) {
        await windowManager.restore();
      }
      await windowManager.show();
      await windowManager.focus();
    } catch (e, st) {
      appLogger.w('Restoring from tray failed', error: e, stackTrace: st);
    }
  }

  /// Quits through the root exit observer, mirroring the title bar's close
  /// path so exit teardown still runs. Overlapping requests join the first.
  Future<void> quitFromTray() {
    if (_quitting) return _quitCompleter?.future ?? Future.value();
    _quitting = true;
    final completer = _quitCompleter = Completer<void>();
    unawaited(() async {
      try {
        await trayManager.destroy();
      } catch (_) {
        // The icon is going away either way.
      }
      _initialized = false;
      try {
        await AppExitService.requestGracefulExit();
      } catch (e, st) {
        appLogger.w('Graceful exit from tray failed; destroying window',
            error: e, stackTrace: st);
        try {
          await windowManager.destroy();
        } catch (fallbackError, fallbackStack) {
          appLogger.e('Window destruction failed; forcing exit',
              error: fallbackError, stackTrace: fallbackStack);
          exit(1);
        }
      } finally {
        completer.complete();
      }
    }());
    return completer.future;
  }

  // ---------------------------------------------------------------------
  // TrayListener
  // ---------------------------------------------------------------------

  @override
  void onTrayIconMouseDown() => unawaited(showWindow());

  @override
  void onTrayIconRightMouseDown() => unawaited(trayManager.popUpContextMenu());

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case _showKey:
        unawaited(showWindow());
      case _exitKey:
        unawaited(quitFromTray());
    }
  }
}
