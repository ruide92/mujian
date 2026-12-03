import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

class ContentTypes {
  ContentTypes._();

  static const String movie = 'movie';
  static const String show = 'show';
  static const String season = 'season';
  static const String episode = 'episode';
  static const String artist = 'artist';
  static const String album = 'album';
  static const String track = 'track';
  static const String collection = 'collection';
  static const String playlist = 'playlist';
  static const String clip = 'clip';

  static const Set<String> musicTypes = {artist, album, track};
  static const Set<String> videoTypes = {movie, show, season, episode};
}

class ContentTypeHelper {
  ContentTypeHelper._();

  static bool isMusicContent(String type) => ContentTypes.musicTypes.contains(type.toLowerCase());

  static bool isVideoContent(String type) => ContentTypes.videoTypes.contains(type.toLowerCase());

  static IconData getLibraryIcon(String type) {
    switch (type.toLowerCase()) {
      case ContentTypes.movie:
        return Symbols.movie_rounded;
      case ContentTypes.show:
        return Symbols.tv_rounded;
      case ContentTypes.artist:
        return Symbols.music_note_rounded;
      case 'photo':
        return Symbols.photo_rounded;
      case 'mixed':
        return Symbols.share_rounded;
      default:
        return Symbols.folder_rounded;
    }
  }
}

/// Utility function to format content ratings by removing country prefixes.
///
/// A server can carry more than one regional rating on one title: Emby stores
/// `US:R / US:Rated R`, and a naive single-prefix strip left that reading as
/// `R / Rated R` — the same certificate twice. Every segment is normalised on
/// its own and the duplicates collapse, so the two-spelling case renders as a
/// single `R`.
String formatContentRating(String? contentRating) {
  if (contentRating == null || contentRating.isEmpty) {
    return '';
  }

  // `us/PG-13`, `US:TV-MA` — a country tag in front of the certificate.
  final countryPrefix = RegExp(r'^[a-z]{2,3}\s*[/:]\s*', caseSensitive: false);
  // `Rated R` is the long spelling of `R`.
  final ratedPrefix = RegExp(r'^rated\s+', caseSensitive: false);

  String normalise(String segment) {
    var value = segment.trim().replaceFirst(countryPrefix, '').trim();
    final shortened = value.replaceFirst(ratedPrefix, '').trim();
    if (shortened.isNotEmpty) value = shortened;
    return value;
  }

  final seen = <String>{};
  final parts = <String>[];
  // Only a spaced slash separates two certificates (`US:R / US:Rated R`).
  // An unspaced one is part of the value itself (`1/foo`), so it stays whole.
  for (final segment in contentRating.split(RegExp(r'\s+/\s+'))) {
    final value = normalise(segment);
    if (value.isEmpty || !seen.add(value.toLowerCase())) continue;
    parts.add(value);
  }

  return parts.isEmpty ? contentRating : parts.join(' / ');
}
