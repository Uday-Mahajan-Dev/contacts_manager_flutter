// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'users_page_dto.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

UsersPageDto _$UsersPageDtoFromJson(Map<String, dynamic> json) => UsersPageDto(
  users: (json['users'] as List<dynamic>)
      .map((e) => RemoteUserDto.fromJson(e as Map<String, dynamic>))
      .toList(),
  total: (json['total'] as num).toInt(),
  skip: (json['skip'] as num).toInt(),
  limit: (json['limit'] as num).toInt(),
);

Map<String, dynamic> _$UsersPageDtoToJson(UsersPageDto instance) =>
    <String, dynamic>{
      'users': instance.users,
      'total': instance.total,
      'skip': instance.skip,
      'limit': instance.limit,
    };
