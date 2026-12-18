import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/core/network/dio_error_mapper.dart';
import 'package:contacts_manager/data/remote/dtos/contact_dto.dart';
import 'package:contacts_manager/data/remote/dtos/remote_mutation_result.dart';
import 'package:contacts_manager/data/remote/dtos/users_page_dto.dart';
import 'package:dio/dio.dart';

/// Abstraction over DummyJSON remote contact endpoints.
abstract interface class ContactsRemoteDataSource {
  Future<Result<UsersPageDto>> fetchUsers({
    required int limit,
    required int skip,
    CancelToken? cancelToken,
  });

  Future<Result<UsersPageDto>> searchUsers({
    required String query,
    int limit = 30,
    int skip = 0,
    CancelToken? cancelToken,
  });

  Future<Result<RemoteCreateResult>> createUser(RemoteUserWritePayload payload);

  Future<Result<RemoteUserDto>> updateUser({
    required int remoteId,
    required RemoteUserWritePayload payload,
  });

  Future<Result<RemoteDeleteResult>> deleteUser({required int remoteId});
}

/// HTTPS-only DummyJSON implementation using allowlisted fields.
class DummyJsonContactsRemoteDataSource implements ContactsRemoteDataSource {
  DummyJsonContactsRemoteDataSource(this._dio) {
    final parsed = Uri.tryParse(_dio.options.baseUrl);
    if (parsed == null ||
        parsed.scheme.toLowerCase() != 'https' ||
        parsed.host.isEmpty) {
      throw ArgumentError.value(
        _dio.options.baseUrl,
        'dio.options.baseUrl',
        'Remote data source requires an HTTPS base URL.',
      );
    }
  }

  static const String selectedFields =
      'firstName,lastName,email,phone,image,company,address';

  final Dio _dio;

  @override
  Future<Result<UsersPageDto>> fetchUsers({
    required int limit,
    required int skip,
    CancelToken? cancelToken,
  }) async {
    if (limit <= 0 || skip < 0) {
      return const FailureResult(
        ValidationFailure(
          userMessage: 'Invalid pagination request.',
          code: 'invalid_remote_pagination',
        ),
      );
    }

    try {
      final response = await _dio.get<dynamic>(
        '/users',
        queryParameters: <String, dynamic>{
          'limit': limit,
          'skip': skip,
          'select': selectedFields,
        },
        cancelToken: cancelToken,
      );
      final map = _requireJsonMap(response.data);
      return Success(UsersPageDto.fromJsonValidated(map));
    } catch (error) {
      return FailureResult(DioErrorMapper.fromException(error));
    }
  }

  @override
  Future<Result<UsersPageDto>> searchUsers({
    required String query,
    int limit = 30,
    int skip = 0,
    CancelToken? cancelToken,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return const FailureResult(
        ValidationFailure(
          userMessage: 'Search query cannot be empty.',
          code: 'empty_search_query',
        ),
      );
    }
    if (limit <= 0 || skip < 0) {
      return const FailureResult(
        ValidationFailure(
          userMessage: 'Invalid search pagination request.',
          code: 'invalid_remote_pagination',
        ),
      );
    }

    try {
      final response = await _dio.get<dynamic>(
        '/users/search',
        queryParameters: <String, dynamic>{
          'q': trimmed,
          'limit': limit,
          'skip': skip,
          'select': selectedFields,
        },
        cancelToken: cancelToken,
      );
      final map = _requireJsonMap(response.data);
      return Success(UsersPageDto.fromJsonValidated(map));
    } catch (error) {
      return FailureResult(DioErrorMapper.fromException(error));
    }
  }

  @override
  Future<Result<RemoteCreateResult>> createUser(
    RemoteUserWritePayload payload,
  ) async {
    try {
      final response = await _dio.post<dynamic>(
        '/users/add',
        data: payload.toAllowlistedJson(),
      );
      final map = _requireJsonMap(response.data);
      final dto = RemoteUserDto.fromJsonValidated(map);
      // DummyJSON POST /users/add always simulates writes and does not persist
      // a unique server-side record (typically returning id=209).
      return Success(RemoteCreateResult(user: dto, isSimulatedResponse: true));
    } catch (error) {
      return FailureResult(DioErrorMapper.fromException(error));
    }
  }

  @override
  Future<Result<RemoteUserDto>> updateUser({
    required int remoteId,
    required RemoteUserWritePayload payload,
  }) async {
    if (remoteId <= 0) {
      return const FailureResult(
        ValidationFailure(
          userMessage: 'Invalid remote user identifier.',
          code: 'invalid_remote_id',
        ),
      );
    }

    try {
      final response = await _dio.put<dynamic>(
        '/users/$remoteId',
        data: payload.toAllowlistedJson(),
      );
      final map = _requireJsonMap(response.data);
      return Success(RemoteUserDto.fromJsonValidated(map));
    } catch (error) {
      return FailureResult(DioErrorMapper.fromException(error));
    }
  }

  @override
  Future<Result<RemoteDeleteResult>> deleteUser({required int remoteId}) async {
    if (remoteId <= 0) {
      return const FailureResult(
        ValidationFailure(
          userMessage: 'Invalid remote user identifier.',
          code: 'invalid_remote_id',
        ),
      );
    }

    try {
      final response = await _dio.delete<dynamic>('/users/$remoteId');
      final map = _requireJsonMap(response.data);
      final dto = RemoteUserDto.fromJsonValidated(map);
      return Success(
        RemoteDeleteResult(
          remoteId: dto.id,
          isDeleted: dto.isDeleted ?? true,
          deletedOn: dto.deletedOn,
        ),
      );
    } catch (error) {
      return FailureResult(DioErrorMapper.fromException(error));
    }
  }

  static Map<String, dynamic> _requireJsonMap(dynamic data) {
    if (data is Map<String, dynamic>) {
      return data;
    }
    throw const FormatException('Expected JSON object response.');
  }
}
