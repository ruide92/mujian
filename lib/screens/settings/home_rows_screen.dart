import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../i18n/strings.g.dart';
import '../../media/media_hub.dart';
import '../../services/settings_service.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/home_hub_layout.dart';
import '../../widgets/app_icon.dart';
import '../../widgets/focusable_list_tile.dart';
import '../../widgets/settings_page.dart';
import '../../widgets/settings_section.dart';

/// Arrange the home screen's rows: reorder them, turn them off, put them back.
///
/// Deliberately arrow buttons rather than drag handles. Reordering by dragging
/// is a pointer-only gesture, and this app runs on a remote as often as on a
/// mouse — a row you cannot move from the sofa is a row you cannot arrange on
/// the device you watch from.
///
/// Order and visibility are written the moment they change, so leaving the page
/// any way at all (back, system back, app killed) keeps what was arranged.
class HomeRowsScreen extends StatefulWidget {
  const HomeRowsScreen({super.key, required this.hubs});

  /// The rows the home currently knows, in server order. Passed in rather than
  /// fetched: the home is the only place that has them, and re-asking every
  /// server to open a settings page would cost a round trip per backend for
  /// data that is already on screen one route below.
  final List<MediaHub> hubs;

  @override
  State<HomeRowsScreen> createState() => _HomeRowsScreenState();
}

class _HomeRowsScreenState extends State<HomeRowsScreen> {
  late List<MediaHub> _rows;
  late Set<String> _hidden;
  late bool _compactDesktopHome;
  late bool _showWatchHistory;

  @override
  void initState() {
    super.initState();
    final service = SettingsService.instance;
    _rows = homeHubEditorRows(widget.hubs, order: service.read(SettingsService.homeHubOrder));
    _hidden = service.read(SettingsService.homeHubHidden).toSet();
    _compactDesktopHome = service.read(SettingsService.homeBentoLayout);
    _showWatchHistory = service.read(SettingsService.showWatchHistoryRow);
  }

  Future<void> _setCompactDesktopHome(bool value) async {
    setState(() => _compactDesktopHome = value);
    await SettingsService.instance.write(SettingsService.homeBentoLayout, value);
  }

  Future<void> _setShowWatchHistory(bool value) async {
    setState(() => _showWatchHistory = value);
    await SettingsService.instance.write(SettingsService.showWatchHistoryRow, value);
  }

  List<String> get _orderKeys => [for (final hub in _rows) hubLayoutKey(hub)];

  Future<void> _persist() async {
    final service = SettingsService.instance;
    await service.write(SettingsService.homeHubOrder, _orderKeys);
    await service.write(SettingsService.homeHubHidden, _hidden.toList()..sort());
  }

  void _move(int index, int delta) {
    final target = index + delta;
    if (target < 0 || target >= _rows.length) return;
    setState(() {
      final row = _rows.removeAt(index);
      _rows.insert(target, row);
    });
    _persist();
  }

  void _toggle(MediaHub hub) {
    final key = hubLayoutKey(hub);
    setState(() {
      if (!_hidden.remove(key)) _hidden.add(key);
    });
    _persist();
  }

  void _reset() {
    setState(() {
      _rows = homeHubEditorRows(widget.hubs, order: const []);
      _hidden = {};
    });
    // Clear rather than write today's server order: the point of "back to the
    // server's order" is to stop overriding it, including when the server
    // reorders its rows later.
    unawaited(SettingsService.instance.write(SettingsService.homeHubOrder, const <String>[]));
    unawaited(SettingsService.instance.write(SettingsService.homeHubHidden, const <String>[]));
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return SettingsPage(
      title: Text(t.settings.homeCategories),
      children: [
        _buildIntro(colorScheme),
        SettingsGroup(
          title: t.settings.homeScreen,
          children: [
            FocusableSwitchListTile(
              key: const ValueKey('home-compact-desktop'),
              secondary: const AppIcon(Symbols.grid_view_rounded),
              title: Text(t.settings.homeBentoLayout),
              subtitle: Text(t.settings.homeBentoLayoutDescription),
              value: _compactDesktopHome,
              onChanged: _setCompactDesktopHome,
            ),
            FocusableSwitchListTile(
              key: const ValueKey('home-watch-history'),
              secondary: const AppIcon(Symbols.history_rounded),
              title: Text(t.settings.showWatchHistoryRow),
              subtitle: Text(t.settings.showWatchHistoryRowDescription),
              value: _showWatchHistory,
              onChanged: _setShowWatchHistory,
            ),
          ],
        ),
        SettingsGroup(
          title: t.settings.homeRows,
          children: [
            if (_rows.isEmpty) _buildEmpty(colorScheme),
            for (var i = 0; i < _rows.length; i++)
              _HomeRowTile(
                hub: _rows[i],
                isHidden: _hidden.contains(hubLayoutKey(_rows[i])),
                canMoveUp: i > 0,
                canMoveDown: i < _rows.length - 1,
                onToggle: () => _toggle(_rows[i]),
                onMoveUp: () => _move(i, -1),
                onMoveDown: () => _move(i, 1),
              ),
          ],
        ),
        SettingsGroup(
          children: [
            TextButton.icon(
              onPressed: _rows.isEmpty ? null : _reset,
              icon: const AppIcon(Symbols.restart_alt_rounded, size: 18),
              label: Text(t.settings.homeRowsReset),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildIntro(ColorScheme colorScheme) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
    child: Text(
      t.settings.homeCategoriesDescription,
      style: TextStyle(fontSize: 12, height: 1.5, color: colorScheme.onSurfaceVariant),
    ),
  );

  Widget _buildEmpty(ColorScheme colorScheme) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
    child: Text(
      t.settings.homeRowsEmpty,
      style: TextStyle(fontSize: 13, height: 1.5, color: colorScheme.onSurfaceVariant),
    ),
  );
}

class _HomeRowTile extends StatelessWidget {
  const _HomeRowTile({
    required this.hub,
    required this.isHidden,
    required this.canMoveUp,
    required this.canMoveDown,
    required this.onToggle,
    required this.onMoveUp,
    required this.onMoveDown,
  });

  final MediaHub hub;
  final bool isHidden;
  final bool canMoveUp;
  final bool canMoveDown;
  final VoidCallback onToggle;
  final VoidCallback onMoveUp;
  final VoidCallback onMoveDown;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final tokens = maybeTokens(context);
    final dimmed = colorScheme.onSurface.withValues(alpha: 0.38);
    final subtitle = [
      hub.serverName,
      if (hub.items.isEmpty) t.settings.homeRowsEmptyRow,
    ].whereType<String>().join(' · ');

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 2),
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 4),
      decoration: BoxDecoration(
        color: colorScheme.onSurface.withValues(alpha: isHidden ? 0.02 : 0.05),
        borderRadius: BorderRadius.circular(tokens?.radiusMd ?? 12),
      ),
      child: Row(
        children: [
          IconButton(
            icon: AppIcon(isHidden ? Symbols.visibility_off_rounded : Symbols.visibility_rounded, size: 20),
            color: isHidden ? dimmed : colorScheme.onSurfaceVariant,
            tooltip: isHidden ? t.settings.homeRowShow : t.settings.homeRowHide,
            onPressed: onToggle,
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  hub.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: isHidden ? dimmed : colorScheme.onSurface,
                  ),
                ),
                if (subtitle.isNotEmpty)
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: colorScheme.onSurfaceVariant),
                  ),
              ],
            ),
          ),
          IconButton(
            icon: const AppIcon(Symbols.keyboard_arrow_up_rounded, size: 22),
            tooltip: t.settings.homeRowMoveUp,
            onPressed: canMoveUp ? onMoveUp : null,
          ),
          IconButton(
            icon: const AppIcon(Symbols.keyboard_arrow_down_rounded, size: 22),
            tooltip: t.settings.homeRowMoveDown,
            onPressed: canMoveDown ? onMoveDown : null,
          ),
        ],
      ),
    );
  }
}
