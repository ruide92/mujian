import 'dart:async';
import '../media/ids.dart';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:plezy/widgets/app_icon.dart';
import '../widgets/server_activities_button.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';
import '../focus/covered_route_focus_boundary.dart';
import '../focus/focusable_action_bar.dart';
import '../focus/hub_vertical_navigation.dart';
import '../focus/locked_hub_controller.dart';
import '../focus/input_mode_tracker.dart';
import '../focus/key_event_utils.dart';

import '../media/media_item.dart';
import '../media/media_rating.dart';
import '../media/media_kind.dart';
import '../media/media_item_types.dart';
import '../media/media_server_client.dart';
import '../media/media_hub.dart';
import '../utils/media_image_helper.dart';
import '../utils/content_utils.dart';
import '../widgets/cycling_media_backdrop.dart';
import 'home/home_bento_header.dart';
import '../widgets/hero_carousel_backdrop.dart';
import '../widgets/optimized_media_image.dart' show ClearLogoImage, blurArtwork;
import '../widgets/rasterized_gradient.dart';
import '../widgets/toolbar_scrim.dart';
import '../widgets/system_clock.dart';
import '../providers/discover_provider.dart';
import '../providers/multi_server_provider.dart';
import '../providers/watch_state_store.dart';
import '../widgets/media_rating_badge.dart';
import '../widgets/rating_bottom_sheet.dart';
import '../widgets/overlay_sheet.dart';
import '../navigation/main_screen_scope.dart';
import '../widgets/hub_section.dart';
import '../widgets/app_menu.dart';
import '../widgets/clickable_cursor.dart';
import '../widgets/loading_indicator_box.dart';
import '../widgets/profile_switching_overlay.dart';
import 'profile/profile_switch_screen.dart';
import 'profile/profile_teardown.dart';
import '../profiles/active_profile_provider.dart';
import '../profiles/profile.dart';
import '../profiles/profile_activation.dart';
import '../profiles/profile_avatar.dart';
import '../services/settings_service.dart';
import '../services/local_playback_history.dart';
import '../widgets/settings_builder.dart';
import '../widgets/fitting_title_text.dart';
import '../widgets/tv_browse_rail.dart';
import '../widgets/tv_spotlight_scaffold.dart';
import '../mixins/refreshable.dart';
import '../mixins/tab_visibility_aware.dart';
import '../i18n/strings.g.dart';
import '../utils/app_logger.dart';
import '../utils/dialogs.dart';
import '../utils/hub_icons.dart';
import '../utils/media_navigation_helper.dart';
import '../utils/provider_extensions.dart';
import '../utils/snackbar_helper.dart';
import '../utils/layout_constants.dart';
import '../utils/home_hub_layout.dart';
import '../utils/home_watch_history.dart';
import '../utils/home_recommendations.dart';
import '../utils/platform_detector.dart';
import '../utils/tone_mapped_logo_image.dart';
import '../theme/mono_tokens.dart';
import 'libraries/content_state_builder.dart';
import 'libraries/state_messages.dart';
import 'main_screen.dart';
import '../navigation/settings_shortcut.dart';
import '../watch_together/watch_together.dart';
import '../providers/companion_remote_provider.dart';
import '../widgets/companion_remote/remote_session_dialog.dart';
import 'companion_remote/mobile_remote_screen.dart';
import 'sessions_screen.dart';
import 'settings/home_rows_screen.dart';

/// Height of the hero's action row: the save disc is the tallest thing in it.
///
/// The deck reserves exactly this much space in the card's copy block and draws
/// the live row in a layer above the page hit-areas ([_heroActionAnchor]); the
/// two must agree or the buttons sit off their slot.
const double _heroActionRowHeight = 46.0;

class DiscoverScreen extends StatefulWidget {
  const DiscoverScreen({super.key});

  @override
  State<DiscoverScreen> createState() => _DiscoverScreenState();
}

class _DiscoverScreenState extends State<DiscoverScreen>
    with Refreshable, ManualRefreshable, FullRefreshable, TabVisibilityAware, FocusableTab, WidgetsBindingObserver {
  static const Duration _heroAutoScrollDuration = Duration(seconds: 8);
  static const Duration _indicatorUpdateInterval = Duration(milliseconds: 200);

  /// Data + refresh policy live in [DiscoverProvider]; this state keeps only
  /// UI concerns (hero carousel, focus, spotlight). The proxy getters keep
  /// the build code reading naturally.
  late final DiscoverProvider _discover;
  int _seenLoadGeneration = 0;

  /// Device-local play times, merged with the server's own last-played stamp
  /// when building the Watch History row. Read once per visit: the provider
  /// refreshes the items, this map changes only when this device plays something.
  Map<String, int> _localPlayedAtMs = const {};

  List<MediaItem> get _onDeck => _discover.onDeck;

  /// The hero's own shelf: unseen titles worth pitching, best first.
  ///
  /// Recomputed only when the provider hands over new lists or the local day
  /// rolls over — the rotation seed is date-salted, so a rebuild in place must
  /// not reshuffle what the user is currently looking at.
  List<MediaItem> _heroRecommendationsCache = const [];
  (List<MediaItem>, List<MediaHub>, int)? _heroRecommendationsCacheKey;

  List<MediaItem> get _heroRecommendations {
    final dayIndex = homeRecommendationDayIndex(DateTime.now());
    final key = (_onDeck, _hubs, dayIndex);
    if (key == _heroRecommendationsCacheKey) return _heroRecommendationsCache;
    final pool = <MediaItem>[..._onDeck, for (final hub in _hubs) ...hub.items];
    _heroRecommendationsCache = buildHomeRecommendations(
      pool,
      // Anything already on a row is not a discovery: the same poster in the
      // hero and one row down is exactly the duplication the user complained
      // about, only taller.
      watchedTitleKeys: {...continueWatchingTitleKeys(_onDeck), ...?_watchHistoryTitleKeys},
      now: DateTime.now(),
    );
    _heroRecommendationsCacheKey = key;
    return _heroRecommendationsCache;
  }

  Set<String>? get _watchHistoryTitleKeys {
    final hub = _watchHistoryHub;
    if (hub == null) return null;
    return {for (final item in hub.items) homeRecommendationTitleKey(item)};
  }

  /// What the carousel actually shows. A library with nothing unseen to offer
  /// falls back to Continue Watching, which is still the most useful thing on
  /// screen when everything has been watched.
  List<MediaItem> get _heroItems {
    final recommendations = _heroRecommendations;
    return recommendations.isEmpty ? _onDeck : recommendations;
  }

  /// The server's rows with the user's arrangement applied — see
  /// [applyHomeHubLayout]. Memoised on the provider's list identity plus the
  /// two settings, because the TV rail keys its cache off this list's identity
  /// and a fresh list per read would defeat it.
  List<MediaHub>? _arrangedHubs;
  List<MediaHub>? _arrangedSource;
  List<String> _arrangedOrder = const [];
  List<String> _arrangedHidden = const [];

  List<MediaHub> get _hubs {
    final source = _discover.hubs;
    final settings = SettingsService.instance;
    final order = settings.read(SettingsService.homeHubOrder);
    final hidden = settings.read(SettingsService.homeHubHidden);
    if (identical(source, _arrangedSource) &&
        listEquals(order, _arrangedOrder) &&
        listEquals(hidden, _arrangedHidden)) {
      return _arrangedHubs!;
    }
    _arrangedSource = source;
    _arrangedOrder = order;
    _arrangedHidden = hidden;
    return _arrangedHubs = applyHomeHubLayout(source, order: order, hidden: hidden);
  }

  bool get _hasMoreContinueWatching => _discover.hasMoreContinueWatching;
  bool get _isLoading => _discover.isLoading;
  bool get _areHubsLoading => _discover.areHubsLoading;
  String? get _errorMessage => _discover.errorMessage == null ? null : t.errors.unableToLoad(context: t.discover.title);

  bool _switchingProfile = false;

  /// Desktop hero: a page is the main poster's width. The posters tucked
  /// under it on both sides sit in the neighbouring page slots, so clicking
  /// one of them selects it instead of opening the main poster. Full width
  /// everywhere else.
  static const double _heroPeekFraction = 0.70;
  late final PageController _heroController = PageController(
    viewportFraction: PlatformDetector.isDesktopOS() ? _heroPeekFraction : 1.0,
  );
  final ScrollController _scrollController = ScrollController();
  final ValueNotifier<int> _heroIndex = ValueNotifier<int>(0);
  Timer? _autoScrollTimer;
  Timer? _indicatorTimer;
  final ValueNotifier<double> _indicatorProgress = ValueNotifier(0.0);
  bool _isAutoScrollPaused = false;
  bool _heroFocusPausedAutoScroll = false;

  /// Hovering the hero holds it still.
  ///
  /// Autoscroll turns the page every 8s. Without this the poster under the
  /// pointer — and the button the pointer is travelling toward — can slide
  /// away mid-click, which was survivable while the only control was a
  /// resume button in the middle of the copy and is not now that the save
  /// button sits at the same edge. Mirrors the TV focus pause below: cancel on
  /// enter, restart on exit unless the user paused it with the corner button.
  bool _heroHoverPausedAutoScroll = false;
  final TvSpotlightController _spotlight = TvSpotlightController();
  bool _isTabVisible = true;

  bool _initialLoadComplete = false;
  bool _pendingTvBrowseRailFocus = false;

  /// The armed rail claim is the screen's first focus (its initial load),
  /// which a root route covering the session holds for the uncover instead of
  /// dropping; see [TvBrowseRailState.requestInitialFocus].
  bool _pendingTvBrowseRailFocusIsInitial = false;

  /// Primary focus when the rail claim was armed, or the stand-in it parked
  /// on; see [_railClaimAbandoned] and [_parkRailClaim].
  FocusNode? _railClaimFocusOrigin;

  GlobalKey<HubSectionState>? _continueWatchingHubKey;
  GlobalKey<HubSectionState>? _watchHistoryHubKey;
  final Map<String, GlobalKey<HubSectionState>> _hubKeysByIdentity = {};
  List<GlobalKey<HubSectionState>> _orderedHubKeys = const [];
  final _tvBrowseRailKey = GlobalKey<TvBrowseRailState>();
  final _hubFocusMemory = HubFocusMemory();

  late FocusNode _heroFocusNode;
  final _actionBarKey = GlobalKey<FocusableActionBarState>();
  final _serverActivitiesButtonKey = GlobalKey<ServerActivitiesButtonState>();
  final _userMenuKey = GlobalKey<AppMenuButtonState<String>>();

  /// The TV error state's Retry action, focusable by the rail claim and the
  /// toolbar's Down handoff.
  final _tvRetryFocusNode = FocusNode(debugLabel: 'discover_tv_retry');

  /// Backend-neutral hero client lookup. Returns the actual
  /// [MediaServerClient] for the item's server (Plex or Jellyfin) so
  /// [MediaImageHelper] uses the right transcoder for sized URLs.
  MediaServerClient? _getMediaClientForItem(MediaItem? item) {
    final serverId = item?.serverId;
    if (serverId == null) {
      return context.tryGetMediaClientForServer(null);
    }
    return context.tryGetMediaClientForServer(ServerId(serverId));
  }

  String _hubIdentity(MediaHub hub) => '${hub.serverId ?? ''}:${hub.identifier ?? hub.id}';

  /// Rebuild the per-hub focus keys, keyed by hub *identity* rather than
  /// list position so a row's focus memory follows it when the provider
  /// re-sorts hubs (library-order change). Existing keys are reused to avoid
  /// mass deep unmounts (ARM32 stack overflow during finalizeTree);
  /// duplicate identities get positional suffixes so two rows can never
  /// share a GlobalKey.
  void _updateHubKeys() {
    final occurrences = <String, int>{};
    final liveIdentities = <String>{};
    final ordered = <GlobalKey<HubSectionState>>[];
    for (final hub in _hubs) {
      var identity = _hubIdentity(hub);
      final occurrence = occurrences.update(identity, (n) => n + 1, ifAbsent: () => 0);
      if (occurrence > 0) identity = '$identity#$occurrence';
      liveIdentities.add(identity);
      ordered.add(_hubKeysByIdentity.putIfAbsent(identity, GlobalKey<HubSectionState>.new));
    }
    _hubKeysByIdentity.removeWhere((identity, _) => !liveIdentities.contains(identity));
    _orderedHubKeys = ordered;
    _continueWatchingHubKey ??= GlobalKey<HubSectionState>();
    _watchHistoryHubKey ??= GlobalKey<HubSectionState>();
  }

  List<GlobalKey<HubSectionState>> get _allHubKeys {
    final keys = <GlobalKey<HubSectionState>>[];
    if (_continueWatchingHubKey != null && _onDeck.isNotEmpty) {
      keys.add(_continueWatchingHubKey!);
    }
    if (_watchHistoryHubKey != null && _watchHistoryHub != null) {
      keys.add(_watchHistoryHubKey!);
    }
    keys.addAll(_orderedHubKeys);
    return keys;
  }

  bool get _isHeroSectionVisible => _heroItems.isNotEmpty && context.settingsRead(SettingsService.showHeroSection);

  // Memoized on provider list identity (the provider always replaces _onDeck/
  // _hubs with fresh instances on change, never mutates in place) so unrelated
  // rebuilds hand TvBrowseRail the same hubs list and its didUpdateWidget
  // fast path — and the cached rail widget below — kick in.
  List<MediaHub>? _tvBrowseHubsCache;
  (List<MediaItem>, List<MediaHub>, bool, String)? _tvBrowseHubsCacheKey;

  List<MediaHub> get _tvBrowseHubs {
    final key = (_onDeck, _hubs, _hasMoreContinueWatching, t.discover.continueWatching);
    if (_tvBrowseHubsCache != null && key == _tvBrowseHubsCacheKey) return _tvBrowseHubsCache!;
    final hubs = <MediaHub>[];
    if (_onDeck.isNotEmpty) {
      hubs.add(_continueWatchingHub);
    }
    hubs.addAll(_hubs.where((hub) => hub.items.isNotEmpty));
    _tvBrowseHubsCache = hubs;
    _tvBrowseHubsCacheKey = key;
    return hubs;
  }

  /// The synthesized Continue Watching row, rendered ahead of the backend hubs
  /// on both the mobile list and the TV rail.
  /// Bento shows the three most recent items; the horizontal row below it
  /// carries the rest so nothing becomes unreachable. Chosen by width, not by
  /// platform: a 6" phone wants one immersive thing (the carousel), a desktop
  /// window wants several at once (the grid).
  static const int _bentoItemCount = 3;

  bool _usesBentoHome(BuildContext context) =>
      !PlatformDetector.isTV() &&
      MediaQuery.sizeOf(context).width >= 720 &&
      _onDeck.isNotEmpty &&
      SettingsService.instance.read(SettingsService.homeBentoLayout);

  /// Continue-watching items the bento did not already show.
  MediaHub get _continueWatchingRemainder {
    final rest = _onDeck.skip(_bentoItemCount).toList(growable: false);
    return MediaHub(
      id: 'continue_watching',
      title: t.discover.continueWatching,
      type: 'mixed',
      identifier: '_continue_watching_',
      size: rest.length + (_hasMoreContinueWatching ? 1 : 0),
      more: _hasMoreContinueWatching,
      items: rest,
    );
  }

  /// A real history shelf, distinct from Continue Watching: finished plays
  /// belong here, while only in-progress items belong in the hero and the
  /// resume row. Both come from the same already-loaded items, so this costs
  /// no extra request.
  MediaHub? get _watchHistoryHub {
    if (!SettingsService.instance.read(SettingsService.showWatchHistoryRow)) return null;
    return buildWatchHistoryHub(
      [..._onDeck, for (final hub in _hubs) ...hub.items],
      title: t.discover.watchHistory,
      localPlayedAtMs: _localPlayedAtMs,
      // A show still on the resume shelf must not reappear here by another
      // episode: two rows showing the same poster reads as duplication.
      continueWatchingTitleKeys: continueWatchingTitleKeys(_onDeck),
    );
  }

  Future<void> _loadLocalPlaybackHistory() async {
    final history = await LocalPlaybackHistory.snapshot();
    if (!mounted || history.isEmpty) return;
    setState(() => _localPlayedAtMs = history);
  }

  Widget _buildBentoHeader() {
    return SliverToBoxAdapter(
      child: HomeBentoHeader(
        items: _onDeck,
        maxItems: _bentoItemCount,
        artworkBuilder: (context, item, size) => _buildBentoArtwork(context, item, size),
        onPlay: (item) => navigateToMediaItem(context, item, playDirectly: true),
        onOpenDetail: (item) => navigateToMediaItem(context, item),
      ),
    );
  }

  Widget _buildBentoArtwork(BuildContext context, MediaItem item, Size size) {
    final aspectRatio = size.height <= 0 ? 16 / 9 : size.width / size.height;
    final paths = item.heroArtCandidates(containerAspectRatio: aspectRatio);
    final fallbackColor = Theme.of(context).colorScheme.surfaceContainerHighest;
    if (paths.isEmpty) return ColoredBox(color: fallbackColor);
    return CyclingMediaBackdrop(
      mediaKey: item.globalKey,
      imagePaths: item.heroRotationPaths(containerAspectRatio: aspectRatio),
      fallbackImagePaths: paths,
      client: _getMediaClientForItem(item),
      active: _isTabVisible,
      width: size.width,
      height: size.height,
      fallbackColor: fallbackColor,
    );
  }

  MediaHub get _continueWatchingHub => MediaHub(
    id: 'continue_watching',
    title: t.discover.continueWatching,
    type: 'mixed',
    identifier: '_continue_watching_',
    size: _onDeck.length + (_hasMoreContinueWatching ? 1 : 0),
    more: _hasMoreContinueWatching,
    items: _onDeck,
  );

  void _setSpotlightItem(MediaItem item) => _spotlight.select(item);

  void _scrollToTop() {
    if (!_scrollController.hasClients) return;
    _scrollController.animateTo(0, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
  }

  void _focusTopActions() {
    if (!(ModalRoute.of(context)?.isCurrent ?? false)) return;
    final actionBar = _actionBarKey.currentState;
    if (actionBar != null) {
      actionBar.requestFocusOnFirst();
      return;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? false)) return;
      _actionBarKey.currentState?.requestFocusOnFirst();
    });
  }

  void _focusTopBoundary() {
    if (!(ModalRoute.of(context)?.isCurrent ?? false)) return;
    if (PlatformDetector.isTV()) {
      _focusTopActions();
    } else if (_isHeroSectionVisible) {
      _heroFocusNode.requestFocus();
    } else {
      _focusTopActions();
    }
    _scrollToTop();
  }

  void _focusContentFromAppBar() {
    if (PlatformDetector.isTV()) {
      // Without a rail, Down reaches Retry on error and is a no-op on an empty
      // Home; arming a claim here would later snap focus off the toolbar.
      if (_tvBrowseHubs.isNotEmpty) {
        _focusTvBrowseRailWhenReady(immediate: true);
      } else if (_errorMessage != null) {
        _tvRetryFocusNode.requestFocus();
      }
      return;
    }

    if (_isHeroSectionVisible) {
      _heroFocusNode.requestFocus();
      return;
    }

    final keys = _allHubKeys;
    if (keys.isNotEmpty) {
      keys.first.currentState?.requestFocusFromMemory();
    }
  }

  void _focusTvBrowseRailWhenReady({bool immediate = false, bool initial = false}) {
    if (!PlatformDetector.isTV()) return;
    if (!_isTabVisible || !(ModalRoute.of(context)?.isCurrent ?? false)) {
      _pendingTvBrowseRailFocus = false;
      return;
    }

    _pendingTvBrowseRailFocus = true;
    _pendingTvBrowseRailFocusIsInitial = initial;
    _railClaimFocusOrigin = FocusManager.instance.primaryFocus;
    if (immediate && _tvBrowseHubs.isNotEmpty) {
      final rail = _tvBrowseRailKey.currentState;
      if (rail != null) {
        _claimTvBrowseRail(rail);
        return;
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!_isTabVisible || !(ModalRoute.of(context)?.isCurrent ?? false)) {
        _pendingTvBrowseRailFocus = false;
        return;
      }
      if (_tvBrowseHubs.isEmpty) {
        _parkRailClaim();
        return;
      }
      final rail = _tvBrowseRailKey.currentState;
      if (rail == null) return;
      _claimTvBrowseRail(rail);
    });
  }

  void _claimTvBrowseRail(TvBrowseRailState rail) {
    _pendingTvBrowseRailFocus = false;
    if (_pendingTvBrowseRailFocusIsInitial) {
      rail.requestInitialFocus();
    } else {
      rail.requestFocus();
    }
  }

  /// While the rail has nothing to show, rest the armed claim on the control
  /// standing in for it — Retry on error, otherwise the toolbar, which holds
  /// the profile menu (#3117) — and keep it armed so hubs landing later still
  /// take focus. A spinner has nothing to rest on, so the claim just waits.
  void _parkRailClaim() {
    final FocusNode? node;
    if (_errorMessage != null) {
      node = _tvRetryFocusNode;
    } else if (_isLoading || _areHubsLoading) {
      return;
    } else {
      node = _actionBarKey.currentState?.firstEnabledFocusNode;
    }
    if (node == null || node.context == null) return;
    if (_pendingTvBrowseRailFocusIsInitial) {
      CoveredRouteFocusBoundary.requestInitialFocus(context, node);
    } else {
      node.requestFocus();
    }
    // A request held under a covering route leaves focus where the claim was
    // armed; that stays the origin until the cover lifts and replays it.
    if (node.canRequestFocus) _railClaimFocusOrigin = node;
  }

  /// Retry leaves the tree as soon as the pass starts, so arm the rail claim
  /// first: whatever replaces it — the rail, Retry again, or the toolbar on an
  /// empty result — inherits focus.
  void _retryTvLoad() {
    _focusTvBrowseRailWhenReady();
    unawaited(_discover.load());
  }

  /// A rail-focus request stays armed while the rail has no hubs to focus
  /// (empty first load), so hubs landing later still receive it. It must not
  /// outlive the user's own navigation: hubs arriving minutes later would
  /// yank the remote off a control the user has since moved to — a sidebar
  /// item, or the profile menu on the toolbar the claim parked on.
  ///
  /// Where focus *sits* cannot tell those apart — MainScreen hands a tab over
  /// while focus is still on the sidebar item that selected it, and that
  /// request is as live as one made from a bare scope. What distinguishes a
  /// stale claim is that focus *moved* off the node it was armed or parked
  /// on. A bare scope — MainScreen's content scope before any child has
  /// focus — is "nowhere yet", not a destination.
  bool get _railClaimAbandoned {
    final node = FocusManager.instance.primaryFocus;
    if (node == null || node is FocusScopeNode || node.context == null) return false;
    return !identical(node, _railClaimFocusOrigin);
  }

  void _applyPendingTvBrowseRailFocus() {
    if (!_pendingTvBrowseRailFocus) return;
    if (_railClaimAbandoned) {
      _pendingTvBrowseRailFocus = false;
      return;
    }
    _focusTvBrowseRailWhenReady(initial: _pendingTvBrowseRailFocusIsInitial);
  }

  /// Handle vertical navigation between hubs
  /// Returns true if the navigation was handled
  bool _handleVerticalNavigation(int hubIndex, bool isUp) {
    final keys = _allHubKeys;
    return navigateVerticalHubRows(
      hubCount: keys.length,
      hubIndex: hubIndex,
      isUp: isUp,
      onTopBoundary: _focusTopBoundary,
      requestFocus: (targetIndex) {
        keys[targetIndex].currentState?.requestFocusFromMemory();
      },
    );
  }

  void _navigateToSidebar() {
    MainScreenFocusScope.focusSidebarOf(context);
  }

  /// One hub row. Kept as a named builder so the sliver list stays readable.
  /// There is deliberately no paired/columnar variant: every comparable app
  /// (Infuse, VidHub, Plex, Jellyfin, Netflix, Apple TV) stacks full-width rows.
  Widget _buildHub(MediaHub hub, int index, {required int rowsBeforeHubs, required bool showServerName}) {
    return HubSection(
      key: index < _orderedHubKeys.length ? _orderedHubKeys[index] : null,
      hub: hub,
      focusMemory: _hubFocusMemory,
      icon: hubIconFor(hub),
      showServerName: showServerName,
      onRefresh: _discover.updateItem,
      onVerticalNavigation: (isUp) => _handleVerticalNavigation(index + rowsBeforeHubs, isUp),
      onNavigateUp: (index == 0 && rowsBeforeHubs == 0) ? _focusTopBoundary : null,
      onNavigateToSidebar: _navigateToSidebar,
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _heroFocusNode = FocusNode(debugLabel: 'hero_section');
    _heroFocusNode.addListener(_onHeroFocusChanged);
    _discover = context.read<DiscoverProvider>();
    _seenLoadGeneration = _discover.loadGeneration;
    _discover.addListener(_onDiscoverChanged);
    _updateHubKeys();
    unawaited(_discover.load());
    unawaited(_loadLocalPlaybackHistory());
    _startAutoScroll();
  }

  /// Mirror provider changes into this state's UI concerns: rebuild, apply
  /// pending TV-rail focus, and keep the hero carousel index in sync — a
  /// fresh [DiscoverProvider.load] resets it, a background Continue Watching
  /// refresh only clamps it.
  /// Everything the build reads from the provider (list identities — the
  /// provider replaces lists on change — plus the scalar flags). Notifies
  /// that leave this unchanged (e.g. a watch-state-driven Continue Watching
  /// refresh that found nothing new) skip the setState so the whole screen —
  /// TV rail included — is not rebuilt for nothing.
  (List<MediaItem>, List<MediaHub>, bool, bool, bool, String?) get _renderSignature =>
      (_onDeck, _hubs, _hasMoreContinueWatching, _isLoading, _areHubsLoading, _discover.errorMessage);

  (List<MediaItem>, List<MediaHub>, bool, bool, bool, String?)? _seenRenderSignature;

  void _onDiscoverChanged() {
    if (!mounted) return;
    final generation = _discover.loadGeneration;
    final isNewLoad = generation != _seenLoadGeneration;
    _seenLoadGeneration = generation;
    final heroOutOfBounds = _heroIndex.value >= _heroItems.length;
    final signature = _renderSignature;
    final renderChanged = isNewLoad || heroOutOfBounds || signature != _seenRenderSignature;
    _seenRenderSignature = signature;

    if (renderChanged) {
      setState(() {
        if (isNewLoad || heroOutOfBounds) _heroIndex.value = 0;
        _updateHubKeys();
      });
    }
    _applyPendingTvBrowseRailFocus();

    if ((isNewLoad || heroOutOfBounds) && _heroController.hasClients && _heroItems.isNotEmpty) {
      _heroController.jumpToPage(_pageFor(0));
    }
    // Focus hero when fresh content lands, but only if no modal route is on top
    if (isNewLoad &&
        !PlatformDetector.isTV() &&
        _heroItems.isNotEmpty &&
        (ModalRoute.of(context)?.isCurrent ?? false)) {
      _heroFocusNode.requestFocus();
    }

    // On initial load, focus content so the user doesn't start on the toolbar.
    // TV also claims once the first pass settles without content — the claim
    // then parks on Retry or the toolbar — since an empty Home otherwise
    // leaves the D-pad nothing to focus (#3117).
    if (!_initialLoadComplete) {
      final hasContent = _onDeck.isNotEmpty || _hubs.isNotEmpty;
      if (PlatformDetector.isTV() && (hasContent || (!_isLoading && !_areHubsLoading))) {
        _initialLoadComplete = true;
        _focusTvBrowseRailWhenReady(initial: true);
      } else if (!PlatformDetector.isTV() && _heroItems.isNotEmpty) {
        _initialLoadComplete = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? false)) return;
          if (_heroFocusNode.canRequestFocus) {
            _heroFocusNode.requestFocus();
          }
        });
      }
    }
  }

  void _onHeroFocusChanged() {
    if (!PlatformDetector.isTV()) return;

    if (_heroFocusNode.hasFocus) {
      _heroFocusPausedAutoScroll = true;
      _autoScrollTimer?.cancel();
      _stopIndicatorProgress();
      return;
    }

    if (_heroFocusPausedAutoScroll) {
      _heroFocusPausedAutoScroll = false;
      if (_isTabVisible && !_isAutoScrollPaused) _startAutoScroll();
    }
  }

  /// Pointer counterpart of [_onHeroFocusChanged]: enter cancels the timer,
  /// exit restarts it unless the user paused with the corner button.
  void _handleHeroHoverChanged(bool hovered) {
    if (hovered) {
      if (_heroHoverPausedAutoScroll) return;
      _heroHoverPausedAutoScroll = true;
      if (_isAutoScrollPaused) return;
      _autoScrollTimer?.cancel();
      _stopIndicatorProgress();
      return;
    }
    if (!_heroHoverPausedAutoScroll) return;
    _heroHoverPausedAutoScroll = false;
    // Re-read the tab gate: the pointer can leave after the tab was hidden,
    // and starting a timer on a hidden tab is the bug #1784 was about.
    if (_isTabVisible && !_isAutoScrollPaused) _startAutoScroll();
  }

  /// Handle key events for the hero section.
  KeyEventResult _handleHeroKeyEvent(FocusNode node, KeyEvent event) {
    final backResult = handleBackKeyAction(event, _navigateToSidebar);
    if (backResult != KeyEventResult.ignored) return backResult;

    return dpadKeyHandler(
      onDown: () {
        final keys = _allHubKeys;
        if (keys.isNotEmpty) keys.first.currentState?.requestFocusFromMemory();
      },
      onUp: _focusTopActions,
      onLeft: () {
        if (_heroIndex.value > 0) {
          _heroController.previousPage(duration: tokens(context).slow, curve: Curves.easeInOut);
        } else {
          _navigateToSidebar();
        }
      },
      onRight: () {
        if (_heroItems.isEmpty) return;
        if (_heroIndex.value < _heroItems.length - 1) {
          _heroController.nextPage(duration: tokens(context).slow, curve: Curves.easeInOut);
        } else {
          // Wrap to the first slide instead of dead-ending on the last one.
          _jumpToHeroPage(0);
        }
      },
      onSelect: () {
        final heroIndex = _heroIndex.value;
        if (_heroItems.isNotEmpty && heroIndex < _heroItems.length) {
          navigateToMediaItem(context, _heroItems[heroIndex], playDirectly: true);
        }
      },
    )(node, event);
  }

  @override
  void dispose() {
    _discover.removeListener(_onDiscoverChanged);
    WidgetsBinding.instance.removeObserver(this);
    _autoScrollTimer?.cancel();
    _indicatorTimer?.cancel();
    _spotlight.dispose();
    _indicatorProgress.dispose();
    _heroIndex.dispose();
    _heroController.dispose();
    _scrollController.dispose();
    _heroFocusNode.removeListener(_onHeroFocusChanged);
    _heroFocusNode.dispose();
    _tvRetryFocusNode.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Restart auto-scroll only if discover tab is visible
      if (_isTabVisible && !_isAutoScrollPaused) _startAutoScroll();
      // Stale hubs refetch on every resume — cheap timestamp check, and a
      // desktop window-focus gain after hours away should refresh too (#1646).
      final startedFullPass = _discover.refreshIfStale();
      // Refresh continue watching on mobile only
      // (on desktop, "resumed" fires on every window focus gain)
      if (!startedFullPass && (Platform.isIOS || Platform.isAndroid)) {
        unawaited(_discover.refreshContinueWatching());
      }
    } else if (state == AppLifecycleState.inactive || state == AppLifecycleState.hidden) {
      // Stop animations to prevent scroll state corruption while backgrounded
      _autoScrollTimer?.cancel();
      _stopIndicatorProgress();
    }
  }

  /// Jump straight to a hero page from its indicator dot.
  ///
  /// The hero auto-advances, so without this the only way back to the first
  /// slide is to wait for the carousel to come around — which is exactly the
  /// complaint that the big screen has no way to "go to the first one".
  void _jumpToHeroPage(int index) {
    if (!_heroController.hasClients || _heroItems.isEmpty) return;
    final clamped = index.clamp(0, _heroItems.length - 1);
    _animateHeroTo(_pageFor(clamped));
    // Restart the dwell timer so the page the user just chose is not advanced
    // away a moment later.
    _startAutoScroll();
  }

  void _startAutoScroll() {
    _autoScrollTimer?.cancel();
    if (PlatformDetector.isTV()) return;
    if (_isAutoScrollPaused) return;
    // A page change (drag, dot tap, deck turn) restarts the dwell timer, but
    // the pointer may still be resting on the hero.
    if (_heroHoverPausedAutoScroll) return;

    _startIndicatorProgress();
    _autoScrollTimer = Timer.periodic(_heroAutoScrollDuration, (timer) {
      if (_heroItems.isEmpty || !_heroController.hasClients || _isAutoScrollPaused) {
        return;
      }

      // Advance in PAGE space, not item space. The deck pads one mirror page
      // at each end (page 0 and page count-1): stepping the real last page to
      // the trailing mirror lets ScrollEndNotification settle it onto page 1,
      // so the ring turns forward forever. Using `(index+1) % length` here
      // mapped the last item straight back to page 1 and produced a visible
      // multi-page rewind instead of a loop. Non-deck layouts have no mirrors,
      // so they still wrap by item.
      if (_heroIndex.value >= _heroItems.length) _heroIndex.value = 0;

      final int nextPage;
      if (_deckMirrors > 0) {
        final currentPage = _heroController.page?.round() ?? _pageFor(_heroIndex.value);
        nextPage = currentPage + 1; // may be the trailing mirror page
      } else {
        nextPage = _pageFor((_heroIndex.value + 1) % _heroItems.length);
      }
      _animateHeroTo(nextPage, duration: const Duration(milliseconds: 500));
      // Wait for page transition to complete before resetting progress
      Future.delayed(const Duration(milliseconds: 500), () {
        if (mounted && !_isAutoScrollPaused) {
          _startIndicatorProgress();
        }
      });
    });
  }

  void _startIndicatorProgress() {
    if (!mounted) return;
    _indicatorTimer?.cancel();
    _indicatorProgress.value = 0.0;
    final totalSteps = _heroAutoScrollDuration.inMilliseconds ~/ _indicatorUpdateInterval.inMilliseconds;
    int step = 0;
    _indicatorTimer = Timer.periodic(_indicatorUpdateInterval, (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      step++;
      _indicatorProgress.value = (step / totalSteps).clamp(0.0, 1.0);
      if (step >= totalSteps) {
        timer.cancel();
      }
    });
  }

  void _stopIndicatorProgress() {
    _indicatorTimer?.cancel();
  }

  void _resetAutoScrollTimer() {
    _autoScrollTimer?.cancel();
    _startAutoScroll();
  }

  void _pauseAutoScroll() {
    setState(() {
      _isAutoScrollPaused = true;
    });
    _autoScrollTimer?.cancel();
    _stopIndicatorProgress();
  }

  void _resumeAutoScroll() {
    setState(() {
      _isAutoScrollPaused = false;
    });
    _startAutoScroll();
  }

  @override
  void onTabHidden() {
    _isTabVisible = false;
    _pendingTvBrowseRailFocus = false;
    _autoScrollTimer?.cancel();
    _stopIndicatorProgress();
    // The pointer is still where it was when the tab is hidden (a covering
    // route does not move it), and a MouseRegion that never sees the exit
    // would leave the hover pause latched — the carousel would come back
    // frozen. Clearing it here means the tab resumes as it was left.
    _heroHoverPausedAutoScroll = false;
  }

  @override
  void onTabShown() {
    _isTabVisible = true;
    unawaited(_loadLocalPlaybackHistory());
    _discover.refreshIfStale();
    if (!_isAutoScrollPaused) {
      _startAutoScroll();
    }
  }

  @override
  void focusActiveTabIfReady() {
    if (PlatformDetector.isTV()) {
      _focusTvBrowseRailWhenReady();
      return;
    }
    _focusTopBoundary();
  }

  // Helper method to calculate visible dot range (max 5 dots)
  ({int start, int end}) _getVisibleDotRange() {
    final totalDots = _heroItems.length;
    if (totalDots <= 5) {
      return (start: 0, end: totalDots - 1);
    }

    // Center the active dot when possible
    final center = _heroIndex.value;
    final int start = (center - 2).clamp(0, totalDots - 5);
    final int end = start + 4; // 5 dots total (0-4 inclusive)

    return (start: start, end: end);
  }

  // Helper method to determine dot size based on position
  double _getDotSize(int dotIndex, int start, int end) {
    final totalDots = _heroItems.length;

    // If we have 5 or fewer dots, all are full size (8px)
    if (totalDots <= 5) {
      return 8.0;
    }

    // First and last visible dots are smaller if there are more items beyond them
    final isFirstVisible = dotIndex == start && start > 0;
    final isLastVisible = dotIndex == end && end < totalDots - 1;

    if (isFirstVisible || isLastVisible) {
      return 5.0; // Smaller edge dots
    }

    return 8.0; // Normal size
  }

  @override
  void manualRefresh() => unawaited(_refreshFromToolbar());

  /// Pushed rather than given its own tab: "who is using the server" is a
  /// question you ask occasionally, not a destination you live in, and an eighth
  /// bottom-bar slot would crowd out the six that people do live in.
  void _openSessions() {
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const SessionsScreen()));
  }

  /// Rows are handed to the editor as a snapshot: it is the only screen holding
  /// them, and re-asking each server to open a settings page would spend a
  /// round trip per backend on data already on screen one route below.
  void _openHomeRows() {
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => HomeRowsScreen(hubs: _discover.hubs)));
  }

  Future<void> _refreshFromToolbar() async {
    final outcome = await _discover.refreshNow();
    if (!mounted) return;
    switch (outcome) {
      case DiscoverRefreshOutcome.failed:
        showErrorSnackBar(context, t.errors.unableToLoad(context: t.discover.title));
      case DiscoverRefreshOutcome.degraded:
        appLogger.w('Discover refresh completed with partial server failures');
      case DiscoverRefreshOutcome.cancelled:
      case DiscoverRefreshOutcome.refreshed:
        break;
    }
  }

  // Public method to refresh content (for normal navigation)
  @override
  void refresh() {
    // A stale-resume refresh must also refetch the home hubs; otherwise new
    // server-side media never appears until a restart (#1646). When fresh,
    // only Continue Watching refetches — one on-deck call, zero hub calls.
    if (_discover.refreshIfStale()) return;
    unawaited(_discover.refreshContinueWatching());
  }

  // Public method to fully reload all content (for profile switches)
  @override
  void fullRefresh() {
    unawaited(_discover.load());
  }

  @override
  void primeRefresh() {
    // `initState` already fired `load()`. On cold start that pass is still
    // running when the online-entry hook primes the tab, and asking again only
    // queues an identical trailing pass — the whole home fan-out twice (#1784).
    // When nothing is in flight (reconnect-from-offline, a first pass that
    // gave up because no server was online yet, or one skipped because the
    // profile was still binding) a real refresh is still owed.
    if (_discover.isLoadInFlight) return;
    fullRefresh();
  }

  /// Whether the loaded hubs span more than one connected server.
  bool _hubsSpanMultipleServers() {
    final serverIds = _hubs.where((hub) => hub.serverId != null).map((hub) => hub.serverId).toSet();
    return serverIds.length > 1;
  }

  Future<void> _handleLogout() async {
    final confirm = await showConfirmDialog(
      context,
      title: t.common.logout,
      message: t.messages.logoutConfirm,
      confirmText: t.common.logout,
      isDestructive: true,
    );

    if (confirm && mounted) {
      await logoutAllProfiles(context);
    }
  }

  void _handleSwitchProfile(BuildContext context) {
    Navigator.of(
      context,
      rootNavigator: true,
    ).push(MaterialPageRoute(builder: (context) => const ProfileSwitchScreen()));
  }

  void _handleOpenSettings(BuildContext context) {
    final mainScope = MainScreenFocusScope.of(context, listen: false);
    if (mainScope != null) {
      mainScope.openSettings?.call();
      return;
    }

    Navigator.push(context, buildSettingsRoute());
  }

  /// Whether the shell is already showing the active profile somewhere else on
  /// this screen — specifically the sidebar's account row.
  ///
  /// The rail renders that row when it is not offline, not TV, and a profile is
  /// active (see `SideNavigationRail`'s `activeProfile`), and it is mounted only
  /// inside [MainScreenFocusScope]. Checking for the scope rather than for a
  /// platform keeps the two in step: a narrow window that drops the sidebar
  /// automatically gets the toolbar avatar back.
  bool _hasSidebarAccountRow(BuildContext context) {
    if (PlatformDetector.isTV()) return false;
    if (!PlatformDetector.shouldUseSideNavigation(context)) return false;
    if (MainScreenFocusScope.of(context, listen: false) == null) return false;
    return context.watch<ActiveProfileProvider?>()?.active != null;
  }

  /// Build the [FocusableAction] wrapping the user menu.
  /// Pulls live state from [ActiveProfileProvider]; the menu reuses
  /// [_userMenuItems] for the menu contents so d-pad and tap paths
  /// stay in sync.
  FocusableAction _buildUserMenuAction(BuildContext context) {
    final activeProvider = context.watch<ActiveProfileProvider>();
    final active = activeProvider.active;
    final profiles = activeProvider.profiles;

    return FocusableAction(
      onPressed: _switchingProfile ? null : () => _userMenuKey.currentState?.showButtonMenu(focusFirstItem: true),
      child: AppMenuButton<String>(
        key: _userMenuKey,
        enabled: !_switchingProfile,
        icon: active != null
            ? ProfileAvatar(profile: active, size: 32, avatarUrl: activeProvider.avatarUrlFor(active.id))
            : const AppIcon(Symbols.account_circle_rounded, fill: 1, size: 32, color: Colors.white),
        tooltip: t.profiles.sectionTitle,
        adaptiveSheet: true,
        anchorAlignment: AppMenuAnchorAlignment.end,
        onSelected: (value) => unawaited(_handleUserMenuAction(context, value)),
        entriesBuilder: (context) =>
            _userMenuItems(context, activeProfile: active, profiles: profiles, activeProvider: activeProvider),
      ),
    );
  }

  List<AppMenuEntry<String>> _userMenuItems(
    BuildContext context, {
    required Profile? activeProfile,
    required List<Profile> profiles,
    required ActiveProfileProvider activeProvider,
  }) {
    final theme = Theme.of(context);
    final switchable = profiles.where((p) => p.id != activeProfile?.id).toList();

    return [
      for (final p in switchable)
        AppMenuItem<String>(
          value: 'profile:${p.id}',
          leading: ProfileAvatar(profile: p, size: 24, avatarUrl: activeProvider.avatarUrlFor(p.id)),
          label: p.displayName,
          trailing: p.isPinProtected
              ? AppIcon(Symbols.lock_rounded, fill: 1, size: 14, color: theme.colorScheme.onSurfaceVariant)
              : null,
        ),
      if (switchable.isNotEmpty) const AppMenuDivider(),
      AppMenuItem<String>(value: 'manage_profiles', icon: Symbols.group_rounded, label: t.profiles.sectionTitle),
      AppMenuItem<String>(value: 'settings', icon: Symbols.settings_rounded, label: t.common.settings),
      AppMenuItem<String>(value: 'logout', icon: Symbols.logout_rounded, label: t.common.logout),
    ];
  }

  Future<void> _handleUserMenuAction(BuildContext context, String value) async {
    if (_switchingProfile) return;
    if (value == 'logout') {
      unawaited(_handleLogout());
      return;
    }
    if (value == 'manage_profiles') {
      _handleSwitchProfile(context);
      return;
    }
    if (value == 'settings') {
      _handleOpenSettings(context);
      return;
    }
    if (value.startsWith('profile:')) {
      final id = value.substring('profile:'.length);
      final active = context.read<ActiveProfileProvider>();
      final target = active.profiles.where((p) => p.id == id).firstOrNull;
      if (target == null) return;
      await _switchProfileFromMenu(target);
    }
  }

  Future<void> _switchProfileFromMenu(Profile profile) async {
    if (_switchingProfile) return;
    setState(() => _switchingProfile = true);
    try {
      await switchProfileFromUi(context, profile);
    } finally {
      if (mounted) {
        setState(() => _switchingProfile = false);
      }
    }
  }

  Widget _buildOverlaidAppBar() {
    final colorScheme = Theme.of(context).colorScheme;
    final foregroundColor = colorScheme.onSurface;
    return ToolbarScrim(
      child: Row(
        children: [
          if (!PlatformDetector.isTV())
            Text(
              t.discover.title,
              style: Theme.of(context).textTheme.titleLarge?.copyWith(color: foregroundColor, fontWeight: .bold),
            ),
          const Spacer(),
          // TV only: a fullscreen leanback app hides the system clock, while a
          // phone status bar and a desktop menu bar already show one.
          if (PlatformDetector.isTV()) ...[
            SystemClock(
              style: Theme.of(context).textTheme.titleMedium?.copyWith(color: foregroundColor, fontWeight: .w500),
            ),
            const SizedBox(width: 12),
          ],
          Consumer2<WatchTogetherProvider, CompanionRemoteProvider>(
            builder: (context, watchTogether, companionRemote, _) {
              final isDesktop = PlatformDetector.shouldActAsRemoteHost(context);
              void openWatchTogether() =>
                  Navigator.push(context, MaterialPageRoute(builder: (_) => const WatchTogetherScreen()));
              void openCompanionRemote() {
                if (isDesktop) {
                  RemoteSessionDialog.show(context);
                } else {
                  Navigator.push(context, MaterialPageRoute(builder: (context) => const MobileRemoteScreen()));
                }
              }

              return FocusableActionBar(
                key: _actionBarKey,
                onNavigateLeft: _navigateToSidebar,
                onNavigateDown: _focusContentFromAppBar,
                actions: [
                  FocusableAction(icon: Symbols.refresh_rounded, iconColor: foregroundColor, onPressed: manualRefresh),
                  // Watch Together
                  FocusableAction(
                    onPressed: openWatchTogether,
                    child: Stack(
                      children: [
                        IconButton(
                          icon: AppIcon(
                            Symbols.group_rounded,
                            fill: watchTogether.isInSession ? 1 : 0,
                            color: watchTogether.isInSession ? colorScheme.primary : foregroundColor,
                          ),
                          onPressed: openWatchTogether,
                          tooltip: t.watchTogether.title,
                        ),
                        // Badges sit over the button they label, so they must
                        // not swallow its hover and clicks (#2846).
                        if (watchTogether.isInSession && watchTogether.participantCount > 1)
                          Positioned(
                            top: 6,
                            right: 6,
                            child: IgnorePointer(
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                                decoration: BoxDecoration(
                                  color: colorScheme.primary,
                                  borderRadius: const BorderRadius.all(Radius.circular(8)),
                                ),
                                child: Text(
                                  '${watchTogether.participantCount}',
                                  style: TextStyle(color: colorScheme.onPrimary, fontSize: 10, fontWeight: .bold),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  // Companion Remote
                  FocusableAction(
                    onPressed: openCompanionRemote,
                    child: Stack(
                      children: [
                        IconButton(
                          icon: AppIcon(
                            Symbols.phone_android_rounded,
                            fill: companionRemote.isConnected ? 1 : 0,
                            color: companionRemote.isConnected ? colorScheme.primary : foregroundColor,
                          ),
                          onPressed: openCompanionRemote,
                          tooltip: t.companionRemote.title,
                        ),
                        if (companionRemote.isConnected)
                          Positioned(
                            top: 6,
                            right: 6,
                            child: IgnorePointer(
                              child: Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: Colors.green,
                                  shape: BoxShape.circle,
                                  border: Border.fromBorderSide(BorderSide(color: foregroundColor, width: 1)),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  // Now Playing — what every server is streaming right now.
                  // Unlike Server Tasks below, this is not gated on a Plex
                  // server being online: both backends answer the session list.
                  FocusableAction(
                    onPressed: _openSessions,
                    child: IconButton(
                      icon: const AppIcon(Symbols.sensors_rounded),
                      tooltip: t.sessions.title,
                      onPressed: _openSessions,
                    ),
                  ),
                  // Row/category editing. Keep the same icon-only chrome as
                  // the surrounding toolbar buttons; the name lives in the
                  // tooltip and on the settings page, not as a lone label.
                  FocusableAction(
                    onPressed: _openHomeRows,
                    child: IconButton(
                      icon: const AppIcon(Symbols.view_stream_rounded),
                      tooltip: t.settings.homeCategories,
                      onPressed: _openHomeRows,
                    ),
                  ),
                  // Server Tasks — Plex-only (`/activities` API has no
                  // Jellyfin equivalent), hide the button entirely on
                  // Jellyfin-only profiles so the chrome doesn't show
                  // a permanently empty popover.
                  if (PlatformDetector.isDesktop(context) &&
                      context.select<MultiServerProvider, bool>((p) => p.hasOnlinePlexServers))
                    FocusableAction(
                      onPressed: () => _serverActivitiesButtonKey.currentState?.togglePanel(),
                      child: ServerActivitiesButton(key: _serverActivitiesButtonKey),
                    ),
                  // Account menu. On the desktop shell the sidebar already
                  // carries the active profile at its foot, opening the same
                  // screen this menu leads to — one avatar per screen, not two.
                  // Mobile has no sidebar and TV hides the rail's account row,
                  // so both keep it here, which is also why this is a build
                  // condition and not a deleted widget.
                  if (!_hasSidebarAccountRow(context)) _buildUserMenuAction(context),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SettingsBuilder(
      prefs: const [
        SettingsService.showServerNameOnHubs,
        SettingsService.showHeroSection,
        SettingsService.homeBentoLayout,
        SettingsService.showWatchHistoryRow,
        SettingsService.hideSpoilers,
        SettingsService.libraryDensity,
        SettingsService.episodePosterMode,
        SettingsService.homeHubOrder,
        SettingsService.homeHubHidden,
      ],
      builder: (context) => _buildContent(context),
    );
  }

  Widget _buildContent(BuildContext context) {
    final svc = SettingsService.instance;
    final showHeroSection = svc.read(SettingsService.showHeroSection);

    if (PlatformDetector.isTV()) {
      return _buildTvContent(context);
    }

    final showServerNameOnHubs = svc.read(SettingsService.showServerNameOnHubs);
    final hubsSpanMultipleServers = _hubsSpanMultipleServers();

    final bottomPadding = MediaQuery.paddingOf(context).bottom;
    final theme = Theme.of(context);
    final continueWatchingHub = _onDeck.isEmpty ? null : _continueWatchingHub;
    final watchHistoryHub = _watchHistoryHub;
    // Rows above the server hubs: Continue Watching (or its bento remainder,
    // which only exists when there are items left) and Watch History. D-pad
    // indices follow the rows that actually rendered.
    final hasContinueRow =
        continueWatchingHub != null && (!_usesBentoHome(context) || _onDeck.length > _bentoItemCount);
    final rowsBeforeHubs = (hasContinueRow ? 1 : 0) + (watchHistoryHub != null ? 1 : 0);
    return Material(
      color: theme.scaffoldBackgroundColor,
      child: Stack(
        children: [
          CustomScrollView(
            controller: _scrollController,
            slivers: [
              // Top of screen: a bento on desktop/tablet, the cinematic
              // carousel on phones. Both replace the old arrangement where the
              // hero and the first row rendered the same items twice.
              Builder(
                builder: (context) {
                  if (_usesBentoHome(context)) return _buildBentoHeader();
                  if (_heroItems.isNotEmpty && showHeroSection) {
                    return _buildHeroSection();
                  }
                  // Add top padding when hero is not shown
                  return SliverToBoxAdapter(
                    child: SizedBox(height: kToolbarHeight + MediaQuery.paddingOf(context).top + 16),
                  );
                },
              ),
              if (_isLoading) LoadingIndicatorBox.sliver,
              if (_errorMessage != null) SliverErrorState(message: _errorMessage!, onRetry: _discover.load),
              if (!_isLoading && _errorMessage == null) ...[
                if (continueWatchingHub != null && !_usesBentoHome(context))
                  SliverToBoxAdapter(
                    child: HubSection(
                      key: _continueWatchingHubKey,
                      hub: continueWatchingHub,
                      focusMemory: _hubFocusMemory,
                      icon: hubIconFor(continueWatchingHub),
                      onRefresh: _discover.updateItem,
                      onRemoveFromContinueWatching: _discover.refreshContinueWatching,
                      isInContinueWatching: true,
                      loadMoreItems: _discover.loadAllContinueWatching,
                      onVerticalNavigation: (isUp) => _handleVerticalNavigation(0, isUp),
                      onNavigateUp: _focusTopBoundary,
                      onNavigateToSidebar: _navigateToSidebar,
                    ),
                  ),

                // Only the items the bento did not already show.
                if (_usesBentoHome(context) && _onDeck.length > _bentoItemCount)
                  SliverToBoxAdapter(
                    child: HubSection(
                      key: _continueWatchingHubKey,
                      hub: _continueWatchingRemainder,
                      focusMemory: _hubFocusMemory,
                      icon: hubIconFor(continueWatchingHub!),
                      onRefresh: _discover.updateItem,
                      onRemoveFromContinueWatching: _discover.refreshContinueWatching,
                      isInContinueWatching: true,
                      loadMoreItems: _discover.loadAllContinueWatching,
                      onVerticalNavigation: (isUp) => _handleVerticalNavigation(0, isUp),
                      onNavigateUp: _focusTopBoundary,
                      onNavigateToSidebar: _navigateToSidebar,
                    ),
                  ),

                // Watch history: finished plays, not resumable ones. It is a
                // separate row so "continue" keeps its single meaning.
                if (watchHistoryHub != null)
                  SliverToBoxAdapter(
                    child: HubSection(
                      key: _watchHistoryHubKey,
                      hub: watchHistoryHub,
                      focusMemory: _hubFocusMemory,
                      icon: hubIconFor(watchHistoryHub),
                      onRefresh: _discover.updateItem,
                      onVerticalNavigation: (isUp) => _handleVerticalNavigation(rowsBeforeHubs - 1, isUp),
                      onNavigateUp: hasContinueRow ? null : _focusTopBoundary,
                      onNavigateToSidebar: _navigateToSidebar,
                    ),
                  ),

                // Recommendation Hubs (Trending, Top in Genre, etc.)
                //
                // One hub per row, full width. A two-column arrangement was
                // tried here and reverted: every comparable app (Infuse, VidHub,
                // Plex, Jellyfin, Netflix, Apple TV) stacks full-width rows, and
                // pairing them cut each hub's carousel in half at an invisible
                // internal boundary so the two rows read as one broken strip.
                for (int i = 0; i < _hubs.length; i++)
                  SliverToBoxAdapter(
                    child: _buildHub(
                      _hubs[i],
                      i,
                      rowsBeforeHubs: rowsBeforeHubs,
                      showServerName: showServerNameOnHubs || hubsSpanMultipleServers,
                    ),
                  ),

                // Show loading skeleton for hubs while they're loading
                if (_areHubsLoading && _hubs.isEmpty)
                  for (int i = 0; i < 3; i++)
                    SliverToBoxAdapter(
                      child: Container(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: .start,
                          children: [
                            Container(
                              width: 200,
                              height: 24,
                              decoration: BoxDecoration(
                                color: theme.colorScheme.surfaceContainerHighest,
                                borderRadius: const BorderRadius.all(Radius.circular(4)),
                              ),
                            ),
                            const SizedBox(height: 16),
                            SizedBox(
                              height: 200,
                              child: ListView.builder(
                                scrollDirection: Axis.horizontal,
                                itemCount: 5,
                                itemBuilder: (context, index) {
                                  return Container(
                                    margin: const EdgeInsets.only(right: 12),
                                    width: 140,
                                    decoration: BoxDecoration(
                                      color: Theme.of(context).colorScheme.surfaceContainerHighest,
                                      borderRadius: BorderRadius.circular(tokens(context).radiusSm),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),

                if (_onDeck.isEmpty && _hubs.isEmpty && !_areHubsLoading)
                  SliverEmptyState(
                    message: t.discover.noContentAvailable,
                    subtitle: t.discover.addMediaToLibraries,
                    icon: Symbols.movie_rounded,
                  ),

                SliverToBoxAdapter(child: SizedBox(height: 24 + bottomPadding)),
              ],
            ],
          ),
          // Overlaid app bar — excluded from default focus traversal so that
          // initial/tab-switch focus lands on content (hero/hubs), not the toolbar.
          // Toolbar buttons are still reachable via explicit UP from hero section.
          Positioned(top: 0, left: 0, right: 0, child: ExcludeFocusTraversal(child: _buildOverlaidAppBar())),
          if (_switchingProfile) const ProfileSwitchingOverlay(),
        ],
      ),
    );
  }

  // Cached so unrelated _buildTvContent rebuilds (loading flags, spotlight
  // geometry) hand Element.updateChild the identical widget instance and the
  // whole rail subtree is skipped. Rebuilt only when its actual inputs change.
  TvBrowseRail? _tvBrowseRailWidget;
  (List<MediaHub>, bool)? _tvBrowseRailWidgetKey;

  Widget _cachedTvBrowseRail(List<MediaHub> browseHubs, {required bool showServerName}) {
    final key = (browseHubs, showServerName);
    if (_tvBrowseRailWidget != null && key == _tvBrowseRailWidgetKey) return _tvBrowseRailWidget!;
    _tvBrowseRailWidgetKey = key;
    return _tvBrowseRailWidget = TvBrowseRail(
      key: _tvBrowseRailKey,
      hubs: browseHubs,
      initialHubId: 'continue_watching',
      focusMemory: _hubFocusMemory,
      showServerName: showServerName,
      iconForHub: (hub, _) => hubIconFor(hub),
      onFocusedItemChanged: _setSpotlightItem,
      onRefresh: _discover.updateItem,
      onRemoveFromContinueWatching: _discover.refreshContinueWatching,
      isContinueWatchingHub: (hub) => hub.isContinueWatchingHub,
      usesContinueWatchingAction: (hub) => hub.usesContinueWatchingAction,
      // Every other hub pages from its server in View All, as on phones; handing
      // it the preview items only showed that preview again.
      loadMoreItems: (hub) => hub.id == 'continue_watching' ? _discover.loadAllContinueWatching : null,
      onNavigateUp: _focusTopActions,
      onNavigateToSidebar: _navigateToSidebar,
      tallPosterScale: TvBrowseRailLayout.compactTallPosterScale,
      widePosterScale: TvBrowseRailLayout.compactEpisodeThumbnailScale,
    );
  }

  // Cached for the same reason: every provider notification (Continue
  // Watching refreshes on return from Detail or the player) rebuilds this
  // screen, and the toolbar was most of that rebuild. Its own content reads
  // only the theme, translations and _switchingProfile; the providers and
  // clock inside it rebuild themselves.
  Widget? _tvToolbarOverlayWidget;
  (ThemeData, Translations, bool)? _tvToolbarOverlayWidgetKey;

  Widget _cachedTvToolbarOverlay() {
    final key = (Theme.of(context), t, _switchingProfile);
    if (_tvToolbarOverlayWidget != null && key == _tvToolbarOverlayWidgetKey) return _tvToolbarOverlayWidget!;
    _tvToolbarOverlayWidgetKey = key;
    return _tvToolbarOverlayWidget = TvToolbarOverlay(child: _buildOverlaidAppBar());
  }

  Widget _buildTvContent(BuildContext context) {
    final svc = SettingsService.instance;
    final hideSpoilers = svc.read(SettingsService.hideSpoilers);
    final showServerNameOnHubs = svc.read(SettingsService.showServerNameOnHubs);
    final hubsSpanMultipleServers = _hubsSpanMultipleServers();
    final browseHubs = _tvBrowseHubs;

    return TvSpotlightScaffold(
      hubs: browseHubs,
      spotlightListenable: _spotlight,
      resolveSpotlight: () => _spotlight.resolve(browseHubs),
      resolveClient: _getMediaClientForItem,
      hideSpoilers: hideSpoilers,
      foreground: Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: [
          if (_isLoading || (_areHubsLoading && browseHubs.isEmpty)) const Center(child: CircularProgressIndicator()),
          if (_errorMessage != null)
            ErrorStateWidget(
              message: _errorMessage!,
              icon: Symbols.error_outline_rounded,
              onRetry: _retryTvLoad,
              actionFocusNode: _tvRetryFocusNode,
              onActionNavigateUp: _focusTopActions,
              onActionNavigateLeft: _navigateToSidebar,
              actionUseBackgroundFocus: true,
            ),
          if (!_isLoading && _errorMessage == null && browseHubs.isEmpty && !_areHubsLoading)
            EmptyStateWidget(
              message: t.discover.noContentAvailable,
              subtitle: t.discover.addMediaToLibraries,
              icon: Symbols.movie_rounded,
            ),
          if (browseHubs.isNotEmpty)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _cachedTvBrowseRail(browseHubs, showServerName: showServerNameOnHubs || hubsSpanMultipleServers),
            ),
          _cachedTvToolbarOverlay(),
          if (_switchingProfile) const ProfileSwitchingOverlay(),
        ],
      ),
    );
  }

  Widget _buildHeroSection() {
    final statusBarHeight = MediaQuery.paddingOf(context).top;
    final useSideNav = PlatformDetector.shouldUseSideNavigation(context);
    final isTv = PlatformDetector.isTV();
    final viewportHeight = MediaQuery.sizeOf(context).height;
    final heroItems = _heroItems;
    final isLandscape = MediaQuery.orientationOf(context) == Orientation.landscape;
    // Desktop: one big poster per page, the neighbours peeking at both edges.
    final useDeck = useSideNav && !isTv;
    // Mobile keeps its fixed hero, except where that would swamp the screen.
    // A landscape phone is shorter than the hero itself: fill the viewport
    // and let the item compact. A short portrait viewport (iPhone Duo, compact
    // phones) caps it at about two thirds so the first hub row still shows.
    final heroHeight = isTv
        ? viewportHeight * 0.82
        : useSideNav
        // 75% of a 1080p window is 810dp, which pushes the first poster row
        // entirely below the fold: nothing tells the user the page scrolls, and
        // the window reads as one giant image. Comparable desktop apps keep a
        // strip of the next row visible, so cap the hero and reserve room.
        ? math.min(viewportHeight * 0.62, viewportHeight - 220)
        : isLandscape
        ? math.min(500 + statusBarHeight, viewportHeight)
        : math.min(500 + statusBarHeight, viewportHeight * 0.65);
    return SliverToBoxAdapter(
      child: Focus(
        focusNode: _heroFocusNode,
        onKeyEvent: _handleHeroKeyEvent,
        child: SizedBox(
          height: heroHeight,
          child: MouseRegion(
            onEnter: (_) => _handleHeroHoverChanged(true),
            onExit: (_) => _handleHeroHoverChanged(false),
            child: LayoutBuilder(
              builder: (context, heroConstraints) {
                final heroWidth = heroConstraints.maxWidth;
                final screenWidth = MediaQuery.sizeOf(context).width;
                final isLargeScreen = ScreenBreakpoints.isWideTabletOrLarger(screenWidth);
                final compact = !isTv && heroHeight < 450;
                final actionAnchor = _heroActionAnchor(
                  heroWidth: heroWidth,
                  viewportFraction: _heroController.viewportFraction,
                  isTv: isTv,
                  compact: compact,
                  isLargeScreen: isLargeScreen,
                );
                return Stack(
                  clipBehavior: Clip.none,
                  children: [
                    if (!useDeck) Positioned.fill(child: _buildHeroBackdrop(heroHeight)),
                    if (useDeck)
                      NotificationListener<ScrollEndNotification>(
                        onNotification: (_) {
                          _settleDeckMirror();
                          return false;
                        },
                        child: Stack(
                          children: [
                            Positioned.fill(
                              child: IgnorePointer(
                                child: AnimatedBuilder(
                                  animation: _heroController,
                                  builder: (context, _) => _buildHeroDeckStage(heroHeight),
                                ),
                              ),
                            ),
                            PageView.builder(
                              controller: _heroController,
                              itemCount: heroItems.length + _deckMirrors,
                              onPageChanged: _onHeroPageChanged,
                              itemBuilder: (context, page) => _buildHeroDeckHitArea(page),
                            ),
                          ],
                        ),
                      )
                    else
                      // The controller pages narrower on a desktop OS; a window
                      // narrow enough to drop the sidebar keeps full-width text
                      // pages, so the viewport is widened back under a clip.
                      LayoutBuilder(
                        builder: (context, constraints) => ClipRect(
                          child: Center(
                            child: SizedBox(
                              width: constraints.maxWidth / _heroController.viewportFraction,
                              height: heroHeight,
                              child: PageView.builder(
                                controller: _heroController,
                                itemCount: heroItems.length,
                                onPageChanged: _onHeroPageChanged,
                                itemBuilder: (context, index) => _buildHeroItem(heroItems[index], heroHeight),
                              ),
                            ),
                          ),
                        ),
                      ),
                    // Page indicators with animated progress and pause/play button.
                    // Hidden on TV only (issue #600: pointer-only control unreachable
                    // via d-pad) — never gated on transient input mode, which back-key
                    // events, BT keyboards, and gamepads can flip on phones/desktop.
                    // The desktop deck has no dots: its pause control sits in the corner.
                    if (!isTv && !useDeck)
                      Positioned(
                        bottom: 16,
                        left: -26,
                        right: 0,
                        // Centered on the same safe width as the hero item above it.
                        child: SafeArea(
                          top: false,
                          bottom: false,
                          child: Row(
                            mainAxisAlignment: .center,
                            children: [
                              _buildHeroPauseButton(),
                              const SizedBox(width: 8),
                              ValueListenableBuilder<int>(
                                valueListenable: _heroIndex,
                                builder: (context, heroIndex, _) {
                                  final range = _getVisibleDotRange();
                                  return Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: List.generate(range.end - range.start + 1, (i) {
                                      final index = range.start + i;
                                      final isActive = heroIndex == index;
                                      final dotSize = _getDotSize(index, range.start, range.end);

                                      return GestureDetector(
                                        behavior: HitTestBehavior.opaque,
                                        onTap: () => _jumpToHeroPage(index),
                                        child: isActive
                                            ? ValueListenableBuilder<double>(
                                                valueListenable: _indicatorProgress,
                                                builder: (context, progress, child) {
                                                  final maxWidth = dotSize * 3;
                                                  final fillWidth = dotSize + ((maxWidth - dotSize) * progress);
                                                  final onSurface = Theme.of(context).colorScheme.onSurface;
                                                  return Container(
                                                    margin: const EdgeInsets.symmetric(horizontal: 4),
                                                    width: maxWidth,
                                                    height: dotSize,
                                                    decoration: BoxDecoration(
                                                      color: onSurface.withValues(alpha: 0.4),
                                                      borderRadius: BorderRadius.circular(dotSize / 2),
                                                    ),
                                                    child: Align(
                                                      alignment: .centerLeft,
                                                      child: Container(
                                                        width: fillWidth,
                                                        height: dotSize,
                                                        decoration: BoxDecoration(
                                                          color: onSurface,
                                                          borderRadius: BorderRadius.circular(dotSize / 2),
                                                        ),
                                                      ),
                                                    ),
                                                  );
                                                },
                                              )
                                            : AnimatedContainer(
                                                duration: tokens(context).slow,
                                                curve: Curves.easeInOut,
                                                margin: const EdgeInsets.symmetric(horizontal: 4),
                                                width: dotSize,
                                                height: dotSize,
                                                decoration: BoxDecoration(
                                                  color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.4),
                                                  borderRadius: BorderRadius.circular(dotSize / 2),
                                                ),
                                              ),
                                      );
                                    }),
                                  );
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (useDeck) Positioned(right: 16, bottom: 12, child: _buildHeroPauseButton()),
                    // The deck's page hit-areas sit above the cards and claim the
                    // whole page, so a button drawn inside a card is a picture of a
                    // button. The real row is drawn here, above them; the card keeps
                    // only its slot. See [_heroActionAnchor].
                    if (useDeck && isLargeScreen)
                      Positioned(
                        left: actionAnchor.left,
                        bottom: actionAnchor.bottom,
                        child: ValueListenableBuilder<int>(
                          valueListenable: _heroIndex,
                          builder: (context, index, _) {
                            if (heroItems.isEmpty) return const SizedBox.shrink();
                            return _buildHeroActions(heroItems[index.clamp(0, heroItems.length - 1)]);
                          },
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  /// Mirror pages the desktop deck pads around its titles: one before the
  /// first and one after the last, so both edges always show a poster and the
  /// ring keeps turning past either end. Zero everywhere else.
  int get _deckMirrors {
    if (_heroItems.length < 2) return 0;
    if (PlatformDetector.isTV() || !PlatformDetector.shouldUseSideNavigation(context)) return 0;
    return 2;
  }

  /// [itemIndex] wrapped into 0..[count], either way round the ring.
  int _wrap(int itemIndex, int count) => ((itemIndex % count) + count) % count;

  /// The PageView position that shows item [itemIndex].
  int _pageFor(int itemIndex) => itemIndex + (_deckMirrors ~/ 2);

  /// The item a deck page at [page] shows; negative on the leading mirror.
  int _itemFor(int page) => page - (_deckMirrors ~/ 2);

  /// Guard against re-entrant settling. ScrollEndNotification fires again for
  /// the jump itself; without this, a mirror page at the edge kept re-entering
  /// the settle path and the deck locked up at the last slide.
  bool _isSettlingMirror = false;

  /// Called when the deck comes to rest: a mirror page is swapped for the real
  /// page it duplicates, in place, so the ring can keep turning that way.
  void _settleDeckMirror() {
    if (_deckMirrors == 0 || !mounted || !_heroController.hasClients) return;
    if (_isSettlingMirror) return;
    final pageCount = _heroItems.length + _deckMirrors;
    final page = _heroController.page;
    if (page == null) return;

    final int? target;
    if (page < 0.5) {
      target = pageCount - 2; // last real slide
    } else if (page > pageCount - 1.5) {
      target = 1; // first real slide
    } else {
      return;
    }

    _isSettlingMirror = true;
    // Keep the logical index in sync before the jump so a pending auto-scroll
    // tick computes its next page from the settled slide, not the mirror.
    _heroIndex.value = _wrap(_itemFor(target), _heroItems.length);
    _heroController.jumpToPage(target);
    // jumpToPage emits its own ScrollEndNotification; clear the guard only
    // after that notification has been delivered.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _isSettlingMirror = false;
    });
  }

  /// Animate to a hero page. Mirror pages are settled by ScrollEndNotification
  /// via [_settleDeckMirror]; do not settle from the animation's own completion
  /// — jumping while the scroll activity is still finishing gets swallowed.
  void _animateHeroTo(int page, {Duration? duration, Curve? curve}) {
    if (duration == null) {
      _heroController.animateToPage(page, duration: tokens(context).slow, curve: curve ?? Curves.easeInOut);
    } else {
      _heroController.animateToPage(page, duration: duration, curve: curve ?? Curves.easeInOut);
    }
  }

  void _onHeroPageChanged(int index) {
    final heroItems = _heroItems;
    if (heroItems.isEmpty) return;
    _heroIndex.value = _wrap(_itemFor(index), heroItems.length);
    _resetAutoScrollTimer();
  }

  Widget _buildHeroPauseButton() {
    return ClickableCursor(
      child: GestureDetector(
        onTap: () {
          if (_isAutoScrollPaused) {
            _resumeAutoScroll();
          } else {
            _pauseAutoScroll();
          }
        },
        child: AppIcon(
          _isAutoScrollPaused ? Symbols.play_arrow_rounded : Symbols.pause_rounded,
          fill: 1,
          color: Theme.of(context).colorScheme.onSurface,
          size: 18,
          semanticLabel: _isAutoScrollPaused ? t.accessibility.autoScrollPlay : t.accessibility.autoScrollPause,
        ),
      ),
    );
  }

  /// Painted content of one deck poster, built once and reused while the
  /// stack moves. Only a card's position, scale and caption opacity change
  /// from frame to frame; the artwork, scrims and text stay as they are.
  final Map<(String, double, double, double, ThemeData), (Widget, Widget)> _deckCardParts = {};

  (Widget, Widget) _deckCardPartsFor(MediaItem heroItem, double heroHeight, Size size) {
    final theme = Theme.of(context);
    if (_deckCardParts.length > 24) _deckCardParts.clear();
    return _deckCardParts.putIfAbsent((
      heroItem.globalKey,
      heroHeight,
      size.width,
      size.height,
      theme,
    ), () => _buildDeckCardParts(heroItem, heroHeight, size));
  }

  (Widget, Widget) _buildDeckCardParts(MediaItem heroItem, double heroHeight, Size size) {
    final colorScheme = Theme.of(context).colorScheme;
    final art = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.6), blurRadius: 28)],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Stack(
          fit: StackFit.expand,
          children: [
            _buildBentoArtwork(context, heroItem, size),
            // Legibility: dark from the copy's side, and a floor that blends
            // the card into the page below it.
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: [
                    Colors.black.withValues(alpha: 0.62),
                    Colors.black.withValues(alpha: 0.28),
                    Colors.black.withValues(alpha: 0),
                  ],
                  stops: const [0, 0.5, 0.85],
                ),
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [colorScheme.surface.withValues(alpha: 0), colorScheme.surface],
                  stops: const [0.55, 1.0],
                ),
              ),
            ),
          ],
        ),
      ),
    );
    // Only the poster in the gate carries the title and buttons. The buttons
    // themselves are drawn above the page hit-areas — see [_heroActionAnchor] —
    // so the card reserves their slot instead of painting a dead copy.
    return (art, _buildHeroItem(heroItem, heroHeight, reserveActions: true));
  }

  /// The desktop hero, painted as a stack. The poster in the gate is on top
  /// at full size; the ones to its left and right are smaller and tucked under
  /// it, so they read as posters it is lying on. Positions follow the page
  /// controller, so a drag or an advance slides the whole stack.
  Widget _buildHeroDeckStage(double heroHeight) {
    final heroItems = _heroItems;
    if (heroItems.isEmpty) return const SizedBox.shrink();
    var page = _pageFor(0).toDouble();
    if (_heroController.hasClients) {
      final live = _heroController.page;
      if (live != null) page = live;
    }
    final base = page.floor();
    // The four pages a drag can show. Order does not matter: every card is
    // keyed by the item it shows, and the painter sorts by distance below.
    final pages = [for (var k = base - 1; k <= base + 2; k++) k];
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth * _heroController.viewportFraction, constraints.maxHeight);
        final cards = [for (final k in pages) (k, heroItems[_wrap(_itemFor(k), heroItems.length)])]
          ..sort((a, b) => (b.$1 - page).abs().compareTo((a.$1 - page).abs()));
        return Stack(
          alignment: .center,
          clipBehavior: .hardEdge,
          children: [
            for (final (k, item) in cards)
              _buildHeroDeckCard(item, heroHeight, k - page, size, key: _deckCardKey(heroItems.length, item, k)),
          ],
        );
      },
    );
  }

  /// One poster of the stack. [d] is its distance from the gate: 0 in it,
  /// -1 and 1 tucked under on either side. It shrinks as it leaves the gate
  /// and its centre slides out to the side position.
  /// Cards are keyed by the item they show, so a card keeps its own artwork
  /// while the stack reorders, and a mirror page takes over from the real page
  /// it copies without a reload. With fewer than four titles the window of
  /// pages can show one item twice, so those are keyed by page instead.
  Key _deckCardKey(int count, MediaItem item, int page) =>
      count >= 4 ? ValueKey<String>(item.globalKey) : ValueKey<String>('deck-page-$page');

  Widget _buildHeroDeckCard(MediaItem heroItem, double heroHeight, double d, Size size, {required Key key}) {
    // The neighbours sit clearly under the gate poster, then slide out from
    // beneath it as the deck turns: a stacked deck, not edge-to-edge pages.
    const sideScale = 0.72;
    const tuck = 0.28; // fraction of a side poster hidden under the gate
    final inGate = (1 - d.abs()).clamp(0.0, 1.0);
    final scale = sideScale + ((1 - sideScale) * inGate);
    final sideWidth = size.width * sideScale;
    final reach = size.width / 2 + (sideWidth / 2) - (sideWidth * tuck);
    final (art, text) = _deckCardPartsFor(heroItem, heroHeight, size);
    return Transform.translate(
      key: key,
      offset: Offset(d * reach, 0),
      child: Transform.scale(
        scale: scale,
        child: Opacity(
          // A tucked poster is dimmed; it brightens as it is drawn into the gate.
          opacity: 0.62 + (0.38 * inGate),
          child: SizedBox(
            width: size.width,
            height: size.height,
            child: Stack(
              fit: StackFit.expand,
              children: [
                art,
                Opacity(opacity: inGate, child: text),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The invisible ground of one deck page. A click on the poster in the gate
  /// plays it; a click on one of the posters tucked under brings it round.
  Widget _buildHeroDeckHitArea(int page) {
    return ClickableCursor(
      child: GestureDetector(behavior: .opaque, onTap: () => _activateDeckPage(page), child: const SizedBox.expand()),
    );
  }

  void _activateDeckPage(int page) {
    final heroItems = _heroItems;
    if (heroItems.isEmpty) return;
    final live = _heroController.hasClients ? _heroController.page : null;
    final inGate = live != null && (live - page).abs() < 0.5;
    if (inGate) {
      navigateToMediaItem(context, heroItems[_wrap(_itemFor(page), heroItems.length)], playDirectly: true);
      return;
    }
    _animateHeroTo(page);
    _startAutoScroll();
  }

  /// Artwork and scrim behind the hero pages. One shared layer instead of
  /// per-page artwork, so a swipe crossfades between backdrops rather than
  /// sliding two images past each other with a hard seam (#2660).
  Widget _buildHeroBackdrop(double heroHeight) {
    final isTv = PlatformDetector.isTV();
    final heroItems = _heroItems;
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: [
          // Vertical-scroll parallax plus a fade/zoom when the hero first shows.
          ClipRect(
            child: AnimatedBuilder(
              animation: _scrollController,
              builder: (context, child) {
                final scrollOffset = _scrollController.hasClients ? _scrollController.offset : 0.0;
                return Transform.translate(offset: Offset(0, scrollOffset * 0.3), child: child);
              },
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0.0, end: 1.0),
                duration: const Duration(milliseconds: 800),
                curve: Curves.easeOut,
                builder: (context, value, child) {
                  return Transform.scale(
                    scale: 1.0 + (0.1 * (1 - value)),
                    child: Opacity(opacity: value, child: child),
                  );
                },
                child: ValueListenableBuilder<int>(
                  valueListenable: _heroIndex,
                  builder: (context, heroIndex, _) => HeroCarouselBackdrop(
                    controller: _heroController,
                    currentIndex: heroIndex,
                    itemCount: heroItems.length,
                    backdropBuilder: (context, index, active, artSize) =>
                        _buildHeroArtwork(heroItems[index], heroHeight, artSize: artSize, active: active),
                  ),
                ),
              ),
            ),
          ),
          // Gradient Overlay - blends into scaffold background. Rasterised:
          // Impeller's GLES gradient shader over the artwork pushed raster
          // frames past 30ms while scrolling a full-size Linux window; the
          // strip texture keeps the hero at flat-quad cost (~2ms).
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            bottom: -4, // Extend past stack bounds to ensure coverage
            child: Builder(
              builder: (context) {
                final bgColor = Theme.of(context).scaffoldBackgroundColor;
                return RasterizedGradient(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    // Reach full bg before the bottom edge so the hero
                    // blends seamlessly into the content below and the
                    // page dots sit on a solid band.
                    colors: [bgColor.withValues(alpha: 0), bgColor.withValues(alpha: 0.9), bgColor, bgColor],
                    stops: isTv ? const [0.25, 0.78, 0.94, 1.0] : const [0.5, 0.85, 0.94, 1.0],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeroArtwork(MediaItem heroItem, double heroHeight, {required Size artSize, required bool active}) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final heroAspectRatio = screenWidth / heroHeight;
    final heroArtPaths = heroItem.heroArtCandidates(containerAspectRatio: heroAspectRatio);
    final fallbackColor = Theme.of(context).colorScheme.surfaceContainerHighest;
    if (heroArtPaths.isEmpty) return ColoredBox(color: fallbackColor);
    // heroClient resolves to the actual server's client (Plex or Jellyfin) so
    // each backend's transcoder builds sized URLs. Size the request to the
    // drift box, which is wider than the hero, so the art stays sharp.
    return blurArtwork(
      CyclingMediaBackdrop(
        mediaKey: heroItem.globalKey,
        imagePaths: heroItem.heroRotationPaths(containerAspectRatio: heroAspectRatio),
        fallbackImagePaths: heroArtPaths,
        client: _getMediaClientForItem(heroItem),
        active: active && _isTabVisible,
        width: artSize.width,
        height: artSize.height,
        fallbackColor: fallbackColor,
        // The hero is ~2.27:1 against a 1.78:1 backdrop, so cover has to drop
        // ~11% off the top and bottom. Centre alignment splits that evenly and
        // lands the cut straight through faces, which sit in the upper third
        // of nearly every key art. Bias the crop window up so the top loses
        // ~6% instead and the discard comes out of the floor.
        alignment: const Alignment(0, -0.35),
      ),
    );
  }

  Widget _buildHeroItem(MediaItem heroItem, double heroHeight, {bool reserveActions = false}) {
    final heroClient = _getMediaClientForItem(heroItem);
    final isEpisode = heroItem.isEpisode;
    final showName = heroItem.grandparentTitle ?? heroItem.displayTitle;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isLargeScreen = ScreenBreakpoints.isWideTabletOrLarger(screenWidth);
    final isTv = PlatformDetector.isTV();
    final alignLeft = isTv || isLargeScreen;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    // A landscape phone hands the hero its whole ~400dp viewport, and a short
    // portrait one its capped height; the usual logo and bottom offset would
    // push the content up into the top bar.
    final compact = !isTv && heroHeight < 450;
    final heroLogoWidth = isTv ? TvLayoutConstants.heroLogoWidth : 400.0;
    final heroLogoHeight = isTv
        ? TvLayoutConstants.heroLogoHeight
        : compact
        ? 80.0
        : 120.0;
    final heroTitleStyle = withDisplaySerif(theme.textTheme.displaySmall)?.copyWith(
      color: colorScheme.onSurface,
      fontWeight: .bold,
      // 60 on desktop: the hero title is the one piece of type allowed to be
      // poster-scale, and the serif needs that size before its stroke contrast
      // is visible. Compact viewports would push it into the logo row, so they
      // keep a smaller step.
      fontSize: isTv ? 52 : (compact ? 40 : 60),
      height: 1.06,
      letterSpacing: isTv ? null : 1.8,
      shadows: [Shadow(color: colorScheme.surface.withValues(alpha: 0.8), blurRadius: 8)],
    );

    final contentTypeLabel = heroItem.isMovie ? t.discover.movie : t.discover.tvShow;

    final metaStyle = TextStyle(color: colorScheme.onSurface, fontSize: isTv ? 18 : 14, fontWeight: .w600);

    final hideSpoilers = SettingsService.instance.read(SettingsService.hideSpoilers);
    final shouldHideSpoiler = hideSpoilers && heroItem.shouldHideSpoiler;

    final heroLabel = isEpisode ? "${heroItem.grandparentTitle}, ${heroItem.title}" : heroItem.title;

    return Semantics(
      label: heroLabel,
      button: true,
      hint: t.accessibility.tapToPlay,
      child: ClickableCursor(
        child: GestureDetector(
          // The artwork lives in the shared backdrop below the PageView, so
          // the page itself must claim taps on its empty area.
          behavior: HitTestBehavior.opaque,
          onTap: () {
            appLogger.d('Activating hero item: ${heroItem.title}');
            navigateToMediaItem(context, heroItem, playDirectly: true);
          },
          child: Stack(
            fit: StackFit.expand,
            clipBehavior: Clip.none,
            children: [
              // Content with responsive alignment. Compact trims the offset
              // but still clears the page indicator row (bottom 16, ~18 tall)
              // that sits over every handheld hero.
              Positioned(
                bottom: _heroCopyBottomInset(isTv: isTv, compact: compact, isLargeScreen: isLargeScreen),
                left: 0,
                right: isTv
                    ? screenWidth * 0.36
                    : isLargeScreen
                    ? 200
                    : 0,
                // Horizontal-only SafeArea: the PageView artwork behind stays
                // full-bleed; the foreground text/buttons clear the landscape
                // notch. Vertical placement is handled by `bottom` above.
                child: SafeArea(
                  top: false,
                  bottom: false,
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: _heroCopyHorizontalInset(isTv: isTv, isLargeScreen: isLargeScreen),
                    ),
                    child: Align(
                      alignment: alignLeft ? Alignment.centerLeft : Alignment.center,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          // A reading column, not a band. Uncapped, the synopsis
                          // on a 1280-wide window runs edge to edge at ~90
                          // characters a line, which is past the point where the
                          // eye can find the next line's start. Every serious
                          // player caps the hero copy; 680 keeps two lines of
                          // Chinese at a comfortable measure.
                          maxWidth: isTv
                              ? TvLayoutConstants.heroContentMaxWidth
                              : isLargeScreen
                              ? 680
                              : double.infinity,
                        ),
                        child: Column(
                          crossAxisAlignment: alignLeft ? CrossAxisAlignment.start : CrossAxisAlignment.center,
                          mainAxisSize: .min,
                          children: [
                            // Show logo, falling back to the name/title. The
                            // logo keeps its slot; the title gets a wider one.
                            LayoutBuilder(
                              builder: (context, constraints) => ClearLogoImage(
                                client: heroClient,
                                logoPath: heroItem.clearLogoPath,
                                width: math.min(heroLogoWidth, constraints.maxWidth),
                                height: heroLogoHeight,
                                fallbackWidth: ClearLogoImage.fallbackWidthFor(
                                  logoWidth: heroLogoWidth,
                                  available: constraints.maxWidth,
                                ),
                                alignment: alignLeft ? Alignment.bottomLeft : Alignment.bottomCenter,
                                // The hero scrim washes artwork toward the scaffold
                                // background; light themes recolor light-toned logos.
                                logoToneTarget: logoToneTargetFor(
                                  surface: theme.scaffoldBackgroundColor,
                                  foreground: colorScheme.onSurface,
                                ),
                                fallbackBuilder: (context) => FittingTitleText(
                                  showName,
                                  style: heroTitleStyle,
                                  textAlign: alignLeft ? TextAlign.left : TextAlign.center,
                                  alignment: alignLeft ? Alignment.centerLeft : Alignment.center,
                                ),
                              ),
                            ),

                            // Metadata: content type, every attributed score,
                            // certificate, year.
                            //
                            // This used to be one hand-built string with a
                            // single anonymous "★ 8.1". That number is Plex's
                            // scalar `rating`, which the Plex Movie agent
                            // usually fills from Rotten Tomatoes — so the one
                            // score on screen was the Tomatometer printed
                            // without its name, and there was no way to tell a
                            // critic score from an audience score. The badges
                            // carry the brand mark and the source's own format
                            // (92%, 8.1, 74), and the bare star survives only as
                            // the fallback for backends that report a number
                            // with no provenance.
                            //
                            // Always built: hub rows often arrive without
                            // ratings (see [_HeroRatingBadges]), and the badges
                            // land a moment later — an enclosing `if` on the
                            // item's current scores would have removed the slot
                            // they need to appear in.
                            const SizedBox(height: 16),
                            Wrap(
                              spacing: 12,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              alignment: alignLeft ? WrapAlignment.start : WrapAlignment.center,
                              children: [
                                Text(contentTypeLabel, style: metaStyle),
                                _HeroRatingBadges(
                                  item: heroItem,
                                  client: heroClient,
                                  textStyle: metaStyle,
                                  foregroundColor: colorScheme.onSurface,
                                  iconSize: isTv ? 18 : 15,
                                ),
                                if (heroItem.contentRating != null)
                                  Text(formatContentRating(heroItem.contentRating!), style: metaStyle),
                                if (heroItem.year != null) Text(heroItem.year.toString(), style: metaStyle),
                              ],
                            ),

                            if (!alignLeft) ...[const SizedBox(height: 20), _buildHeroActions(heroItem)],

                            if (heroItem.summary != null && !shouldHideSpoiler) ...[
                              const SizedBox(height: 12),
                              RichText(
                                maxLines: isTv ? 3 : 2,
                                overflow: .ellipsis,
                                textAlign: alignLeft ? TextAlign.left : TextAlign.center,
                                text: TextSpan(
                                  style: TextStyle(
                                    color: colorScheme.onSurface.withValues(alpha: 0.7),
                                    fontSize: isTv ? 18 : 14,
                                    height: isTv ? 1.45 : 1.4,
                                  ),
                                  children: [
                                    if (isEpisode && heroItem.parentIndex != null && heroItem.index != null)
                                      TextSpan(
                                        text: 'S${heroItem.parentIndex}, E${heroItem.index}: ',
                                        style: TextStyle(fontWeight: .bold, color: colorScheme.onSurface),
                                      ),
                                    TextSpan(
                                      text: heroItem.summary?.isNotEmpty == true
                                          ? heroItem.summary!
                                          : t.messages.noDescriptionAvailable,
                                    ),
                                  ],
                                ),
                              ),
                            ] else if (shouldHideSpoiler &&
                                isEpisode &&
                                heroItem.parentIndex != null &&
                                heroItem.index != null) ...[
                              const SizedBox(height: 12),
                              Text(
                                'S${heroItem.parentIndex}, E${heroItem.index}: ${heroItem.title}',
                                maxLines: 2,
                                overflow: .ellipsis,
                                textAlign: alignLeft ? TextAlign.left : TextAlign.center,
                                style: TextStyle(
                                  color: colorScheme.onSurface.withValues(alpha: 0.7),
                                  fontSize: isTv ? 18 : 14,
                                  height: isTv ? 1.45 : 1.4,
                                ),
                              ),
                            ],

                            if (alignLeft) ...[
                              SizedBox(height: isTv ? 28 : 20),
                              // The deck keeps the row's space here but draws
                              // the real row above the page hit-areas; see
                              // [_heroActionAnchor]. Without the slot the copy
                              // below the meta line would jump on every slide.
                              if (reserveActions)
                                SizedBox(height: _heroActionRowHeight, width: _heroActionRowHeight)
                              else
                                _buildHeroActions(heroItem),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The hero's action row: resume/open, then the save affordance.
  ///
  /// Two actions, not four. "Add to playlist", "shuffle" and the rest live on
  /// the detail page and the context menu — the first screen is for deciding
  /// what to watch, and every control added here taxes that decision.
  Widget _buildHeroActions(MediaItem heroItem) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildSmartPlayButton(heroItem),
        const SizedBox(width: 10),
        _HeroSaveAction(item: heroItem, client: _getMediaClientForItem(heroItem)),
      ],
    );
  }

  /// Where the hero copy block starts, measured from the hero's bottom edge.
  double _heroCopyBottomInset({required bool isTv, required bool compact, required bool isLargeScreen}) => isTv
      ? 88
      : compact
      ? 44
      : isLargeScreen
      ? 80
      : 50;

  /// Horizontal inset of the hero copy inside its card.
  double _heroCopyHorizontalInset({required bool isTv, required bool isLargeScreen}) =>
      isTv ? TvLayoutConstants.horizontalInset : (isLargeScreen ? 40 : 24);

  /// Where the action row sits, in hero-local coordinates.
  ///
  /// The deck paints each card — artwork, copy and buttons — inside a stack of
  /// cards narrower than the hero, and the page hit-areas sit above that stack
  /// and swallow pointer events whole: a button drawn there is a picture of a
  /// button. So the deck reserves the row's space in the card and draws the
  /// real row once more in a layer above the hit-areas. Both sides read this
  /// anchor, so the reserved slot and the live row cannot drift apart.
  ({double left, double bottom}) _heroActionAnchor({
    required double heroWidth,
    required double viewportFraction,
    required bool isTv,
    required bool compact,
    required bool isLargeScreen,
  }) {
    final cardLeft = (heroWidth - (heroWidth * viewportFraction)) / 2;
    return (
      left: cardLeft + _heroCopyHorizontalInset(isTv: isTv, isLargeScreen: isLargeScreen),
      bottom: _heroCopyBottomInset(isTv: isTv, compact: compact, isLargeScreen: isLargeScreen),
    );
  }

  Widget _buildSmartPlayButton(MediaItem rawHeroItem) {
    return Builder(
      builder: (context) {
        // The on-deck snapshot refetches shortly after a watch event; the store
        // patch bridges the gap so "minutes left" never lags.
        final heroItem = context.withFreshWatchState(rawHeroItem);
        final hasProgress = heroItem.hasActiveProgress;
        final isTv = PlatformDetector.isTV();
        // The hero now pitches unseen titles, which can be a whole series. A
        // series has no single file to start, so the button opens the episode
        // list instead of lying about it — the label and icon follow suit.
        final opensSeries = heroItem.kind == MediaKind.show || heroItem.kind == MediaKind.season;

        final minutesLeft = hasProgress ? ((heroItem.durationMs! - heroItem.viewOffsetMs!) / 60_000).round() : 0;

        final progress = hasProgress ? heroItem.viewOffsetMs! / heroItem.durationMs! : 0.0;

        return ListenableBuilder(
          listenable: _heroFocusNode,
          builder: (context, _) {
            final showFocus = isTv && _heroFocusNode.hasFocus && InputModeTracker.isKeyboardMode(context);
            final colorScheme = Theme.of(context).colorScheme;
            final backgroundColor = showFocus ? colorScheme.primary : Colors.white;
            final foregroundColor = showFocus ? colorScheme.onPrimary : Colors.black;
            return InkWell(
              onTap: () {
                appLogger.d('Playing: ${heroItem.title}');
                // Routed through the shared navigation helper so a series
                // opens its detail surface rather than handing the player a
                // container it cannot play.
                navigateToMediaItem(context, heroItem, playDirectly: true);
              },
              borderRadius: BorderRadius.all(Radius.circular(isTv ? 32 : 24)),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                curve: Curves.easeOutCubic,
                padding: .symmetric(horizontal: isTv ? 34 : 24, vertical: isTv ? 16 : 12),
                decoration: BoxDecoration(
                  color: backgroundColor,
                  borderRadius: BorderRadius.all(Radius.circular(isTv ? 32 : 24)),
                  boxShadow: showFocus
                      ? [BoxShadow(color: colorScheme.primary.withValues(alpha: 0.35), blurRadius: 28, spreadRadius: 4)]
                      : null,
                ),
                child: Row(
                  mainAxisSize: .min,
                  children: [
                    AppIcon(
                      opensSeries ? Symbols.info_rounded : Symbols.play_arrow_rounded,
                      fill: opensSeries ? 0 : 1,
                      size: isTv ? 28 : 20,
                      color: foregroundColor,
                    ),
                    SizedBox(width: isTv ? 12 : 8),
                    if (hasProgress) ...[
                      // Progress bar
                      Container(
                        width: isTv ? 56 : 40,
                        height: isTv ? 8 : 6,
                        decoration: BoxDecoration(
                          color: foregroundColor.withValues(alpha: 0.25),
                          borderRadius: BorderRadius.all(Radius.circular(isTv ? 4 : 3)),
                        ),
                        child: FractionallySizedBox(
                          alignment: .centerLeft,
                          widthFactor: progress,
                          child: Container(
                            decoration: BoxDecoration(
                              color: foregroundColor,
                              borderRadius: BorderRadius.all(Radius.circular(isTv ? 3 : 2)),
                            ),
                          ),
                        ),
                      ),
                      SizedBox(width: isTv ? 12 : 8),
                      Text(
                        t.discover.minutesLeft(minutes: minutesLeft),
                        style: TextStyle(
                          color: foregroundColor,
                          fontSize: isTv ? 18 : 14,
                          fontWeight: isTv ? FontWeight.w700 : FontWeight.w600,
                        ),
                      ),
                    ] else
                      Text(
                        opensSeries ? t.common.details : t.common.play,
                        style: TextStyle(
                          color: foregroundColor,
                          fontSize: isTv ? 18 : 14,
                          fontWeight: isTv ? FontWeight.w700 : FontWeight.w600,
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// The hero's second action: 收藏 where the backend models favourites, ★评分
/// where it does not.
///
/// The two are not interchangeable. Plex has no user favourites at all —
/// [MediaServerClient.setFavorite] throws `UnsupportedError` there and
/// `ServerCapabilities.plex.userFavorites` is false — while Jellyfin and Emby
/// have favourites and no numeric rating. Painting one heart for both would
/// leave a dead button on every Plex library, so the icon and the write follow
/// the server's capabilities, exactly like the rating chip on the detail page.
class _HeroSaveAction extends StatefulWidget {
  const _HeroSaveAction({required this.item, required this.client});

  final MediaItem item;
  final MediaServerClient? client;

  @override
  State<_HeroSaveAction> createState() => _HeroSaveActionState();
}

class _HeroSaveActionState extends State<_HeroSaveAction> {
  bool _hovered = false;
  bool _busy = false;

  /// Local echoes of the two writable states. The item handed in is a copy
  /// from the provider and never mutates, so the button has to remember what
  /// it just wrote; the next provider refresh replaces this widget's item and
  /// the fields are re-read from it.
  late bool _favorite = widget.item.isFavorite == true;
  late double? _rating = widget.item.userRating;

  @override
  void didUpdateWidget(_HeroSaveAction oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Adopt the server's word whenever it actually changed, and only then:
    // a provider refresh hands over a new item instance every load, so
    // re-reading unconditionally would wipe a write the user just made and
    // the toggle would appear to bounce back.
    if (oldWidget.item.isFavorite != widget.item.isFavorite) {
      _favorite = widget.item.isFavorite == true;
    }
    if (oldWidget.item.userRating != widget.item.userRating) {
      _rating = widget.item.userRating;
    }
    if (oldWidget.item.globalKey != widget.item.globalKey) {
      _favorite = widget.item.isFavorite == true;
      _rating = widget.item.userRating;
    }
  }

  bool get _supportsFavorites => widget.client?.capabilities.userFavorites ?? false;
  bool get _supportsRating => widget.client?.capabilities.numericUserRating ?? false;

  bool get _ratingActive => (_rating ?? 0) > 0;

  Future<void> _toggleFavorite() async {
    final client = widget.client;
    if (client == null || _busy) return;
    final next = !_favorite;
    setState(() {
      _favorite = next;
      _busy = true;
    });
    try {
      await client.setFavorite(widget.item, next);
    } catch (error) {
      appLogger.w('Hero favourite failed for ${widget.item.globalKey}: $error');
      if (!mounted) return;
      setState(() => _favorite = !next);
      showErrorSnackBar(context, t.rateSheet.favoriteFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openRatingSheet() async {
    final client = widget.client;
    if (client == null) return;
    final item = context.withFreshWatchState(widget.item);
    Widget builder(BuildContext sheetContext) => RatingBottomSheet(
      item: item,
      serverClient: client,
      onServerRatingChanged: (value) {
        if (mounted) setState(() => _rating = value);
      },
      onServerFavoriteChanged: (value) {
        if (mounted) setState(() => _favorite = value);
      },
    );

    // The home tab lives inside the shell's OverlaySheetHost, so the sheet
    // rises from the same place every other sheet does; the modal is the
    // fallback for a hero rendered outside that host (tests, deep links).
    final controller = OverlaySheetController.maybeOf(context);
    if (controller != null) {
      await controller.show(showDragHandle: true, builder: builder);
      return;
    }
    await showModalBottomSheet<void>(context: context, showDragHandle: true, builder: builder);
  }

  @override
  Widget build(BuildContext context) {
    // The hero's buttons are pointer/touch targets: nothing in this row is in
    // the D-pad focus chain, so on a ten-foot UI the control would be visible
    // and unreachable. TV keeps the single honest action it already had.
    if (PlatformDetector.isTV()) return const SizedBox.shrink();
    if (!_supportsFavorites && !_supportsRating) return const SizedBox.shrink();
    if (widget.client == null) return const SizedBox.shrink();

    // Plex can rate but not favourite; Jellyfin can favourite but not rate.
    final usesFavorite = _supportsFavorites && !_supportsRating;
    final active = usesFavorite ? _favorite : _ratingActive;
    // One glyph, two fill states — the app's convention for every toggle it
    // draws (see the Watch Together button). Mixing a border variant with a
    // fill axis paints the outline twice on some symbol sets.
    final icon = usesFavorite ? Symbols.favorite_rounded : Symbols.star_rounded;
    final label = usesFavorite ? (active ? t.rateSheet.favorited : t.rateSheet.favorite) : t.mediaMenu.rate;
    // The disc is the tallest thing in the row, so it sets the row's height.
    const size = _heroActionRowHeight;

    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        toggled: usesFavorite ? active : null,
        label: label,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _busy ? null : (usesFavorite ? _toggleFavorite : _openRatingSheet),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOut,
              width: size,
              height: size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                // Glass, not a second white pill: the play button is the
                // primary action and must stay the loudest thing in the row.
                color: Colors.white.withValues(alpha: _hovered ? 0.24 : 0.14),
                border: Border.all(color: Colors.white.withValues(alpha: _hovered ? 0.34 : 0.22)),
              ),
              child: Center(
                child: AppIcon(
                  icon,
                  fill: active ? 1 : 0,
                  size: 22,
                  color: active && usesFavorite ? const Color(0xFFFF5A6E) : Colors.white,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The hero's score row, with a fetch behind it.
///
/// Hub responses are not detail responses: on Emby the home rows answer from
/// `/Items/Latest`-shaped payloads that carry no `CommunityRating` /
/// `CriticRating`, so every hero slide would show a bare "电视剧 2026" and the
/// badges would look broken. The item's own `/Items/{id}` response does carry
/// them (and the app's API cache already stores those responses), so an item
/// that arrives without scores asks for its detail once and fills the row in
/// when it lands.
///
/// One request per item, per screen lifetime: the state lives with the card, so
/// a page turn re-uses what was already resolved, and the rating sheet's own
/// writes never re-trigger it.
class _HeroRatingBadges extends StatefulWidget {
  const _HeroRatingBadges({
    required this.item,
    required this.client,
    required this.textStyle,
    required this.foregroundColor,
    required this.iconSize,
  });

  final MediaItem item;
  final MediaServerClient? client;
  final TextStyle textStyle;
  final Color foregroundColor;
  final double iconSize;

  @override
  State<_HeroRatingBadges> createState() => _HeroRatingBadgesState();
}

class _HeroRatingBadgesState extends State<_HeroRatingBadges> {
  List<MediaRatingSource>? _ratings;

  @override
  void initState() {
    super.initState();
    _ratings = mediaRatingsFor(widget.item);
    if (_ratings!.isEmpty) unawaited(_fetchScores());
  }

  @override
  void didUpdateWidget(_HeroRatingBadges oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.globalKey == widget.item.globalKey) return;
    _ratings = mediaRatingsFor(widget.item);
    if (_ratings!.isEmpty) unawaited(_fetchScores());
  }

  Future<void> _fetchScores() async {
    final client = widget.client;
    if (client == null) return;
    final key = widget.item.globalKey;
    try {
      final detail = await client.fetchItem(widget.item.id);
      if (!mounted || widget.item.globalKey != key || detail == null) return;
      final ratings = mediaRatingsFor(detail, fallbackItem: widget.item);
      if (ratings.isEmpty) return;
      setState(() => _ratings = ratings);
    } catch (error) {
      // A missing score is not worth a banner on the first screen; the row
      // simply stays as it arrived.
      appLogger.d('Hero scores unavailable for $key: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final ratings = _ratings;
    if (ratings == null || ratings.isEmpty) return const SizedBox.shrink();
    return InlineRatingBadges(
      ratings: ratings,
      textStyle: widget.textStyle,
      foregroundColor: widget.foregroundColor,
      iconSize: widget.iconSize,
    );
  }
}
