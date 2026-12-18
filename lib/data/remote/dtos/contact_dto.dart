import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:equatable/equatable.dart';
import 'package:json_annotation/json_annotation.dart';

part 'contact_dto.g.dart';

@JsonSerializable()
class ContactCompanyDto extends Equatable {
  const ContactCompanyDto({this.name, this.title});

  factory ContactCompanyDto.fromJson(Map<String, dynamic> json) =>
      _$ContactCompanyDtoFromJson(json);

  final String? name;
  final String? title;

  Map<String, dynamic> toJson() => _$ContactCompanyDtoToJson(this);

  @override
  List<Object?> get props => [name, title];
}

@JsonSerializable()
class ContactAddressDto extends Equatable {
  const ContactAddressDto({this.city, this.country});

  factory ContactAddressDto.fromJson(Map<String, dynamic> json) =>
      _$ContactAddressDtoFromJson(json);

  final String? city;
  final String? country;

  Map<String, dynamic> toJson() => _$ContactAddressDtoToJson(this);

  @override
  List<Object?> get props => [city, country];
}

/// Typed DTO representing only allowlisted DummyJSON user fields.
///
/// Sensitive mock fields returned by DummyJSON (`password`, `ssn`, `ein`,
/// `bank`, `crypto`, `ip`, `macAddress`) are intentionally excluded.
@JsonSerializable()
class RemoteUserDto extends Equatable {
  const RemoteUserDto({
    required this.id,
    this.firstName,
    this.lastName,
    this.email,
    this.phone,
    this.image,
    this.company,
    this.address,
    this.isDeleted,
    this.deletedOn,
  });

  factory RemoteUserDto.fromJson(Map<String, dynamic> json) =>
      _$RemoteUserDtoFromJson(json);

  factory RemoteUserDto.fromJsonValidated(Map<String, dynamic> json) {
    final rawId = json['id'];
    if (rawId is! int || rawId <= 0) {
      throw const FormatException('Invalid remote user id.');
    }
    final rawCompany = json['company'];
    if (rawCompany != null && rawCompany is! Map<String, dynamic>) {
      throw const FormatException('Invalid remote company object.');
    }
    final rawAddress = json['address'];
    if (rawAddress != null && rawAddress is! Map<String, dynamic>) {
      throw const FormatException('Invalid remote address object.');
    }
    return RemoteUserDto.fromJson(json);
  }

  final int id;
  final String? firstName;
  final String? lastName;
  final String? email;
  final String? phone;
  final String? image;
  final ContactCompanyDto? company;
  final ContactAddressDto? address;
  final bool? isDeleted;
  final String? deletedOn;

  Map<String, dynamic> toJson() => _$RemoteUserDtoToJson(this);

  @override
  List<Object?> get props => [
    id,
    firstName,
    lastName,
    email,
    phone,
    image,
    company,
    address,
    isDeleted,
    deletedOn,
  ];
}

/// Allowlisted write payload sent to DummyJSON create/update endpoints.
class RemoteUserWritePayload extends Equatable {
  const RemoteUserWritePayload({
    required this.firstName,
    this.lastName = '',
    required this.email,
    required this.phone,
    this.companyName,
    this.jobTitle,
    this.city,
    this.country,
  });

  factory RemoteUserWritePayload.fromDraft(ContactDraft draft) {
    return RemoteUserWritePayload(
      firstName: draft.firstName,
      lastName: draft.lastName,
      email: draft.email ?? '',
      phone: draft.phone ?? '',
      companyName: draft.companyName,
      jobTitle: draft.jobTitle,
      city: draft.city,
      country: draft.country,
    );
  }

  final String firstName;
  final String lastName;
  final String email;
  final String phone;
  final String? companyName;
  final String? jobTitle;
  final String? city;
  final String? country;

  Map<String, dynamic> toAllowlistedJson() {
    final map = <String, dynamic>{
      'firstName': firstName,
      'lastName': lastName,
      'email': email,
      'phone': phone,
    };
    if (companyName != null || jobTitle != null) {
      map['company'] = <String, dynamic>{
        if (companyName != null) 'name': companyName,
        if (jobTitle != null) 'title': jobTitle,
      };
    }
    if (city != null || country != null) {
      map['address'] = <String, dynamic>{
        if (city != null) 'city': city,
        if (country != null) 'country': country,
      };
    }
    return map;
  }

  @override
  List<Object?> get props => [
    firstName,
    lastName,
    email,
    phone,
    companyName,
    jobTitle,
    city,
    country,
  ];
}
