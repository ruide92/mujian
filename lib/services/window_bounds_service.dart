import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Rect;

import 'package:screen_retriever/screen_retriever.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import '../utils/app_logger.dart';
import '../utils/platform_detector.dart';

/// Remembers the main window's geometry across launches.
///
/// Every desktop app this one is measured against (Infuse, VidHub, Plex
/// Desktop, VS Code) reopens where it was left; [windows/runner/main.cpp] can
/// only hard-code one origin and size, so the restored value has to come from
/// Dart after the engine starts.
///
/// Geometry is device-local, not a synced setting: it lives in
/// [SharedPreferences] rather than [SettingsService], which would otherwise
/// export it to another machine on settings export.
///
/// Bounds are only saved while the window is neither maximized nor fullscreen —
/// Windows reports the maximized rectangle from `getBounds()`, and persisting
/// that would leave an unmaximized window stuck at screen size.
class WindowBoundsService with WindowListener {
  WindowBoundsService._();

  static final WindowBoundsService instance = WindowBoundsService._();

  static const String _boundsKey = 'desktop.window.bounds';
  static const String _maximizedKey = 'desktop.window.maximized';

  /// Smallest rectangle we will restore. Anything below this is a window the
  /// user could not resize back out of.
  static const Rect _minSize = Rect.fromLTWH(0, 0, 640, 400);

  /// How long to wait after the last resize/move before writing. Dragging fires
  /// these continuously.
  static const Duration _saveDebounce = Duration(milliseconds: 500);

  bool _attached = false;
  Timer? _saveTimer;

  /// Applies a stored geometry and starts tracking changes. Safe to call more
  /// than once.
  Future<void> restoreAndListen() async {
    if (_attached || !PlatformDetector.isDesktopOS()) return;
    _attached = true;
    windowManager.addListener(this);

    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_boundsKey);
      if (raw != null) {
        final saved = _decodeBounds(raw);
        if (saved == null) {
          await prefs.remove(_boundsKey);
        } else if (await _isReachable(saved)) {
          await windowManager.setBounds(saved);
        } else {
          // The monitor it was on is gone; the runner's default is better than
          // a window off the edge of every display.
          appLogger.i('Discarding window bounds that no longer land on a display');
          await prefs.remove(_boundsKey);
        }
      }
      if (prefs.getBool(_maximizedKey) ?? false) {
        await windowManager.maximize();
      }
    } catch (e, st) {
      // Cosmetic only: a failed restore must not block startup.
      appLogger.w('Restoring window bounds failed', error: e, stackTrace: st);
    }
  }

  /// Drops the stored geometry, e.g. when the user asks for the default size.
  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_boundsKey);
    await prefs.remove(_maximizedKey);
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(_saveDebounce, () => unawaited(_save()));
  }

  Future<void> _save() async {
    try {
      if (await windowManager.isFullScreen()) return;
      final prefs = await SharedPreferences.getInstance();
      final maximized = await windowManager.isMaximized();
      await prefs.setBool(_maximizedKey, maximized);
      // Keep the last unmaximized rectangle so unmaximizing after a relaunch
      // does not snap to full-screen size.
      if (maximized) return;
      final bounds = await windowManager.getBounds();
      if (bounds.width < _minSize.width || bounds.height < _minSize.height) return;
      await prefs.setString(_boundsKey, _encodeBounds(bounds));
    } catch (e) {
      appLogger.d('Saving window bounds failed: $e');
    }
  }

  /// A saved rectangle is usable when it overlaps some display by enough area
  /// that the title bar can be grabbed.
  Future<bool> _isReachable(Rect bounds) async {
    try {
      final displays = await screenRetriever.getAllDisplays();
      if (displays.isEmpty) return true;
      for (final display in displays) {
        final visible = Rect.fromLTWH(
          display.visiblePosition?.dx ?? 0,
          display.visiblePosition?.dy ?? 0,
          display.visibleSize?.width ?? display.size.width,
          display.visibleSize?.height ?? display.size.height,
        );
        final overlap = visible.intersect(bounds);
        if (overlap.width >= 160 && overlap.height >= 120) return true;
      }
      return false;
    } catch (_) {
      // Without display information, trusting the saved value is the better
      // failure: the window manager clamps what it can.
      return true;
    }
  }

  static String _encodeBounds(Rect bounds) => jsonEncode(<String, double>{
        'l': bounds.left,
        't': bounds.top,
        'w': bounds.width,
        'h': bounds.height,
      });

  static Rect? _decodeBounds(String raw) {
    try {
      final map = jsonDecode(raw);
      if (map is! Map) return null;
      final l = (map['l'] as num?)?.toDouble();
      final t = (map['t'] as num?)?.toDouble();
      final w = (map['w'] as num?)?.toDouble();
      final h = (map['h'] as num?)?.toDouble();
      if (l == null || t == null || w == null || h == null) return null;
      if (w < _minSize.width || h < _minSize.height) return null;
      if (w > 20000 || h > 20000) return null;
      return Rect.fromLTWH(l, t, w, h);
    } catch (_) {
      return null;
    }
  }

  // ---------------------------------------------------------------------
  // WindowListener
  // ---------------------------------------------------------------------

  @override
  void onWindowResize() => _scheduleSave();

  @override
  void onWindowMove() => _scheduleSave();

  @override
  void onWindowMaximize() => _scheduleSave();

  @override
  void onWindowUnmaximize() => _scheduleSave();
}
