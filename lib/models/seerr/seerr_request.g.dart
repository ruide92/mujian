// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'seerr_request.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

SeerrRequest _$SeerrRequestFromJson(Map<String, dynamic> json) => SeerrRequest(
  id: (json['id'] as num).toInt(),
  status: SeerrRequestStatus.fromCode((json['status'] as num?)?.toInt()),
  is4k: json['is4k'] as bool?,
  media: json['media'] == null
      ? null
      : SeerrMediaInfo.fromJson(json['media'] as Map<String, dynamic>),
  seasons: (json['seasons'] as List<dynamic>?)
      ?.map((e) => SeerrRequestSeason.fromJson(e as Map<String, dynamic>))
      .toList(),
  requestedBy: json['requestedBy'] == null
      ? null
      : SeerrRequester.fromJson(json['requestedBy'] as Map<String, dynamic>),
  createdAt: _parseCreatedAt(json['createdAt']),
);

SeerrRequester _$SeerrRequesterFromJson(Map<String, dynamic> json) =>
    SeerrRequester(
      id: (json['id'] as num?)?.toInt(),
      displayName: json['displayName'] as String?,
      username: json['username'] as String?,
      avatar: json['avatar'] as String?,
    );

SeerrRequestSeason _$SeerrRequestSeasonFromJson(Map<String, dynamic> json) =>
    SeerrRequestSeason(seasonNumber: (json['seasonNumber'] as num).toInt());
