import 'package:contacts_manager/data/remote/dtos/contact_dto.dart';
import 'package:equatable/equatable.dart';
import 'package:json_annotation/json_annotation.dart';

part 'users_page_dto.g.dart';

/// Paginated DummyJSON `/users` and `/users/search` response envelope.
@JsonSerializable()
class UsersPageDto extends Equatable {
  const UsersPageDto({
    required this.users,
    required this.total,
    required this.skip,
    required this.limit,
  });

  factory UsersPageDto.fromJson(Map<String, dynamic> json) =>
      _$UsersPageDtoFromJson(json);

  factory UsersPageDto.fromJsonValidated(Map<String, dynamic> json) {
    final rawUsers = json['users'];
    final rawTotal = json['total'];
    final rawSkip = json['skip'];
    final rawLimit = json['limit'];

    if (rawUsers is! List) {
      throw const FormatException('Expected users list in response.');
    }
    if (rawTotal is! int ||
        rawTotal < 0 ||
        rawSkip is! int ||
        rawSkip < 0 ||
        rawLimit is! int ||
        rawLimit < 0) {
      throw const FormatException('Invalid pagination metadata in response.');
    }

    final parsedUsers = <RemoteUserDto>[];
    for (final item in rawUsers) {
      if (item is! Map<String, dynamic>) {
        throw const FormatException('Invalid user item in response list.');
      }
      parsedUsers.add(RemoteUserDto.fromJsonValidated(item));
    }

    return UsersPageDto(
      users: parsedUsers,
      total: rawTotal,
      skip: rawSkip,
      limit: rawLimit,
    );
  }

  final List<RemoteUserDto> users;
  final int total;
  final int skip;
  final int limit;

  Map<String, dynamic> toJson() => _$UsersPageDtoToJson(this);

  @override
  List<Object?> get props => [users, total, skip, limit];
}
