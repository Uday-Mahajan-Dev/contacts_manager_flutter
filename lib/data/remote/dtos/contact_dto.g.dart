// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'contact_dto.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

ContactCompanyDto _$ContactCompanyDtoFromJson(Map<String, dynamic> json) =>
    ContactCompanyDto(
      name: json['name'] as String?,
      title: json['title'] as String?,
    );

Map<String, dynamic> _$ContactCompanyDtoToJson(ContactCompanyDto instance) =>
    <String, dynamic>{'name': instance.name, 'title': instance.title};

ContactAddressDto _$ContactAddressDtoFromJson(Map<String, dynamic> json) =>
    ContactAddressDto(
      city: json['city'] as String?,
      country: json['country'] as String?,
    );

Map<String, dynamic> _$ContactAddressDtoToJson(ContactAddressDto instance) =>
    <String, dynamic>{'city': instance.city, 'country': instance.country};

RemoteUserDto _$RemoteUserDtoFromJson(Map<String, dynamic> json) =>
    RemoteUserDto(
      id: (json['id'] as num).toInt(),
      firstName: json['firstName'] as String?,
      lastName: json['lastName'] as String?,
      email: json['email'] as String?,
      phone: json['phone'] as String?,
      image: json['image'] as String?,
      company: json['company'] == null
          ? null
          : ContactCompanyDto.fromJson(json['company'] as Map<String, dynamic>),
      address: json['address'] == null
          ? null
          : ContactAddressDto.fromJson(json['address'] as Map<String, dynamic>),
      isDeleted: json['isDeleted'] as bool?,
      deletedOn: json['deletedOn'] as String?,
    );

Map<String, dynamic> _$RemoteUserDtoToJson(RemoteUserDto instance) =>
    <String, dynamic>{
      'id': instance.id,
      'firstName': instance.firstName,
      'lastName': instance.lastName,
      'email': instance.email,
      'phone': instance.phone,
      'image': instance.image,
      'company': instance.company,
      'address': instance.address,
      'isDeleted': instance.isDeleted,
      'deletedOn': instance.deletedOn,
    };
