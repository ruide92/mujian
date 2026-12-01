import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../connection/connection.dart';
import '../../i18n/strings.g.dart';
import '../../media/media_browser_dialect.dart';
import '../../profiles/active_profile_binder.dart';
import '../../profiles/active_profile_provider.dart';
import '../../profiles/profile.dart';
import '../../profiles/profile_connection.dart';
import '../../services/jellyfin_auth_header.dart';
import '../../services/jellyfin_auth_service.dart';
import '../../services/jellyfin_mappers.dart';
import '../../utils/app_version.dart';
import '../../utils/device_identity.dart';
import '../profile/profile_switch_screen.dart';
import '../settings/connection_persistence.dart';

@visibleForTesting
bool shouldCreateLocalJellyfinProfile({
  required Profile? targetProfile,
  required Profile? activeProfile,
  required bool hasProfiles,
}) {
  return targetProfile == null && activeProfile == null && !hasProfiles;
}

@visibleForTesting
bool shouldPromptForJellyfinProfileSelection({
  required Profile? targetProfile,
  required Profile? activeProfile,
  required bool hasProfiles,
}) {
  return targetProfile == null && activeProfile == null && hasProfiles;
}

/// The pre-authentication service with the app's real client identity.
///
/// [dialect] is what the server *is*, not what the user picked: the sign-in
/// flow probes first and reads the product from `/System/Info/Public`, so by
/// the time anyone signs in the dialect is known.
Future<JellyfinConnectionAuthService> buildMediaBrowserAuthService(MediaBrowserDialect dialect) async {
  final clientVersion = (await AppVersion.current()).versionOrUnknown;
  final identity = await DeviceIdentityService.resolve();
  return JellyfinConnectionAuthService(
    clientName: jellyfinClientName(identity),
    clientVersion: clientVersion,
    deviceName: jellyfinDeviceName(identity),
    dialect: dialect,
  );
}

/// Binds a freshly authenticated [connection] to a profile and commits it.
///
/// One path for every way in — the add-server form, the user picker, Quick
/// Connect — so they cannot drift in what they persist. The optional first-run
/// profile, the connection and the ownership row are committed together by
/// [persistAndBindConnection]; the active client is rebound only when the
/// bound profile is the active one.
///
/// Returns whether the connection is bound. Reports through [onError] and
/// returns `false` when no profile could be bound. Navigates only to ask for
/// a profile; it never pops, because callers differ: the first-run flow
/// replaces its route, the settings form pops.
Future<bool> bindMediaBrowserConnection({
  required BuildContext context,
  required JellyfinConnection connection,
  Profile? targetProfile,
  required void Function(String message) onError,
}) async {
  final activeProvider = context.read<ActiveProfileProvider>();
  await activeProvider.initialize();
  if (!context.mounted) return false;
  var boundProfile = targetProfile ?? activeProvider.active;
  if (shouldPromptForJellyfinProfileSelection(
    targetProfile: targetProfile,
    activeProfile: activeProvider.active,
    hasProfiles: activeProvider.profiles.isNotEmpty,
  )) {
    await Navigator.of(
      context,
      rootNavigator: true,
    ).push<bool>(MaterialPageRoute(builder: (_) => const ProfileSwitchScreen(requireSelection: true)));
    if (!context.mounted) return false;
    boundProfile = activeProvider.active;
    if (boundProfile == null) {
      onError(t.messages.noProfilesAvailable);
      return false;
    }
  }

  Profile? firstRunProfile;
  if (shouldCreateLocalJellyfinProfile(
    targetProfile: targetProfile,
    activeProfile: boundProfile,
    hasProfiles: activeProvider.profiles.isNotEmpty,
  )) {
    final now = DateTime.now();
    firstRunProfile = Profile.local(
      id: 'local-${const Uuid().v4()}',
      displayName: connection.userName.isNotEmpty ? connection.userName : connection.serverName,
      sortOrder: now.millisecondsSinceEpoch,
      createdAt: now,
    );
    boundProfile = firstRunProfile;
  }

  final profile = boundProfile;
  if (profile == null) {
    onError(t.messages.noProfilesAvailable);
    return false;
  }

  await persistAndBindConnection(
    context: context,
    connection: connection,
    bindToProfile: ProfileConnection(
      profileId: profile.id,
      connectionId: connection.id,
      userToken: connection.accessToken,
      userIdentifier: connection.userId,
      tokenAcquiredAt: DateTime.now(),
    ),
    firstRunProfile: firstRunProfile,
  );

  if (!context.mounted) return false;
  if (profile.id == activeProvider.activeId) {
    await context.read<ActiveProfileBinder>().rebindIfActive(profile.id);
  }
  return true;
}

/// Absolute URL of a not-yet-authenticated user's profile picture, or `null`
/// when they have none. Same unauthenticated legacy route the signed-in
/// avatar uses, so a server that shows one shows the other.
String? publicUserAvatarUrl({required String baseUrl, required String userId, required String? tag}) =>
    jellyfinUserImageUrl(baseUrl: baseUrl, userId: userId, tag: tag);
