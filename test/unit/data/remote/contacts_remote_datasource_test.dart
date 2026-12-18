import 'package:contacts_manager/core/constants/app_constants.dart';
import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/core/network/dio_client.dart';
import 'package:contacts_manager/data/remote/contacts_remote_datasource.dart';
import 'package:contacts_manager/data/remote/dtos/contact_dto.dart';
import 'package:contacts_manager/data/remote/dtos/remote_mutation_result.dart';
import 'package:contacts_manager/data/remote/dtos/users_page_dto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockDio extends Mock implements Dio {}

void main() {
  late _MockDio mockDio;
  late DummyJsonContactsRemoteDataSource dataSource;

  setUp(() {
    mockDio = _MockDio();
    when(
      () => mockDio.options,
    ).thenReturn(BaseOptions(baseUrl: AppConstants.apiBaseUrl));
    dataSource = DummyJsonContactsRemoteDataSource(mockDio);
  });

  group('DummyJsonContactsRemoteDataSource', () {
    test(
      'GET /users passes limit, skip, and allowlisted select fields',
      () async {
        when(
          () => mockDio.get<dynamic>(
            '/users',
            queryParameters: any(named: 'queryParameters'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => Response<dynamic>(
            requestOptions: RequestOptions(path: '/users'),
            statusCode: 200,
            data: {
              'users': [
                {
                  'id': 1,
                  'firstName': 'Emily',
                  'lastName': 'Johnson',
                  'email': 'emily@example.com',
                  'phone': '+1 555-0100',
                },
              ],
              'total': 208,
              'skip': 20,
              'limit': 20,
            },
          ),
        );

        final result = await dataSource.fetchUsers(limit: 20, skip: 20);

        expect(result, isA<Success<UsersPageDto>>());
        final page = (result as Success<UsersPageDto>).value;
        expect(page.total, 208);
        expect(page.users.single.id, 1);

        final captured =
            verify(
                  () => mockDio.get<dynamic>(
                    '/users',
                    queryParameters: captureAny(named: 'queryParameters'),
                    cancelToken: any(named: 'cancelToken'),
                  ),
                ).captured.single
                as Map<String, dynamic>;

        expect(captured['limit'], 20);
        expect(captured['skip'], 20);
        expect(
          captured['select'],
          'firstName,lastName,email,phone,image,company,address',
        );
      },
    );

    test(
      'GET /users/search queries with q, limit, skip, select, and CancelToken',
      () async {
        final token = CancelToken();
        when(
          () => mockDio.get<dynamic>(
            '/users/search',
            queryParameters: any(named: 'queryParameters'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => Response<dynamic>(
            requestOptions: RequestOptions(path: '/users/search'),
            statusCode: 200,
            data: {'users': <dynamic>[], 'total': 0, 'skip': 0, 'limit': 30},
          ),
        );

        final result = await dataSource.searchUsers(
          query: 'emily',
          cancelToken: token,
        );

        expect(result, isA<Success<UsersPageDto>>());
        verify(
          () => mockDio.get<dynamic>(
            '/users/search',
            queryParameters: {
              'q': 'emily',
              'limit': 30,
              'skip': 0,
              'select': 'firstName,lastName,email,phone,image,company,address',
            },
            cancelToken: token,
          ),
        ).called(1);
      },
    );

    test(
      'POST /users/add sends allowlisted payload and flags simulated DummyJSON ID 209',
      () async {
        when(
          () => mockDio.post<dynamic>('/users/add', data: any(named: 'data')),
        ).thenAnswer(
          (_) async => Response<dynamic>(
            requestOptions: RequestOptions(path: '/users/add'),
            statusCode: 201,
            data: {
              'id': 209,
              'firstName': 'Alice',
              'lastName': 'Cooper',
              'email': 'alice@example.com',
              'phone': '+1 555-0100',
            },
          ),
        );

        const payload = RemoteUserWritePayload(
          firstName: 'Alice',
          lastName: 'Cooper',
          email: 'alice@example.com',
          phone: '+1 555-0100',
        );
        final result = await dataSource.createUser(payload);

        expect(result, isA<Success<RemoteCreateResult>>());
        final created = (result as Success<RemoteCreateResult>).value;
        expect(created.user.id, 209);
        expect(created.isSimulatedResponse, isTrue);

        final sentBody =
            verify(
                  () => mockDio.post<dynamic>(
                    '/users/add',
                    data: captureAny(named: 'data'),
                  ),
                ).captured.single
                as Map<String, dynamic>;
        expect(
          sentBody.keys,
          containsAll(['firstName', 'lastName', 'email', 'phone']),
        );
        expect(sentBody.containsKey('localId'), isFalse);
        expect(sentBody.containsKey('password'), isFalse);
      },
    );

    test('PUT /users/{id} updates user with allowlisted payload', () async {
      when(
        () => mockDio.put<dynamic>('/users/5', data: any(named: 'data')),
      ).thenAnswer(
        (_) async => Response<dynamic>(
          requestOptions: RequestOptions(path: '/users/5'),
          statusCode: 200,
          data: {
            'id': 5,
            'firstName': 'Emily',
            'lastName': 'Updated',
            'email': 'emily@example.com',
            'phone': '+1 555-0105',
          },
        ),
      );

      final result = await dataSource.updateUser(
        remoteId: 5,
        payload: const RemoteUserWritePayload(
          firstName: 'Emily',
          lastName: 'Updated',
          email: 'emily@example.com',
          phone: '+1 555-0105',
        ),
      );

      expect(result, isA<Success<RemoteUserDto>>());
      expect((result as Success<RemoteUserDto>).value.lastName, 'Updated');

      final sentBody =
          verify(
                () => mockDio.put<dynamic>(
                  '/users/5',
                  data: captureAny(named: 'data'),
                ),
              ).captured.single
              as Map<String, dynamic>;
      expect(sentBody, {
        'firstName': 'Emily',
        'lastName': 'Updated',
        'email': 'emily@example.com',
        'phone': '+1 555-0105',
      });
      expect(sentBody.containsKey('id'), isFalse);
      expect(sentBody.containsKey('password'), isFalse);
    });

    test('DELETE /users/{id} parses simulated deletion metadata', () async {
      when(() => mockDio.delete<dynamic>('/users/5')).thenAnswer(
        (_) async => Response<dynamic>(
          requestOptions: RequestOptions(path: '/users/5'),
          statusCode: 200,
          data: {
            'id': 5,
            'firstName': 'Emily',
            'isDeleted': true,
            'deletedOn': '2026-12-17T10:00:00.000Z',
          },
        ),
      );

      final result = await dataSource.deleteUser(remoteId: 5);

      expect(result, isA<Success<RemoteDeleteResult>>());
      final deleted = (result as Success<RemoteDeleteResult>).value;
      expect(deleted.remoteId, 5);
      expect(deleted.isDeleted, isTrue);
      expect(deleted.deletedOn, '2026-12-17T10:00:00.000Z');
    });

    test(
      'maps timeouts, HTTP 5xx/404, and malformed non-Map bodies to AppFailure',
      () async {
        when(
          () => mockDio.get<dynamic>(
            '/users',
            queryParameters: any(named: 'queryParameters'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenThrow(
          DioException(
            requestOptions: RequestOptions(path: '/users'),
            type: DioExceptionType.receiveTimeout,
          ),
        );
        expect(
          await dataSource.fetchUsers(limit: 20, skip: 0),
          const FailureResult<UsersPageDto>(TimeoutFailure()),
        );

        when(
          () => mockDio.put<dynamic>('/users/999', data: any(named: 'data')),
        ).thenThrow(
          DioException(
            requestOptions: RequestOptions(path: '/users/999'),
            type: DioExceptionType.badResponse,
            response: Response(
              requestOptions: RequestOptions(path: '/users/999'),
              statusCode: 404,
              data: {'message': 'User with id 999 not found'},
            ),
          ),
        );
        final notFound = await dataSource.updateUser(
          remoteId: 999,
          payload: const RemoteUserWritePayload(
            firstName: 'X',
            email: 'x@example.com',
            phone: '1234567',
          ),
        );
        expect(notFound, isA<FailureResult<RemoteUserDto>>());
        expect(
          ((notFound as FailureResult<RemoteUserDto>).failure as ServerFailure)
              .statusCode,
          404,
        );

        when(() => mockDio.delete<dynamic>('/users/1')).thenAnswer(
          (_) async => Response<dynamic>(
            requestOptions: RequestOptions(path: '/users/1'),
            statusCode: 200,
            data: '<html>unexpected proxy error</html>',
          ),
        );
        final malformed = await dataSource.deleteUser(remoteId: 1);
        expect(malformed, isA<FailureResult<RemoteDeleteResult>>());
        expect(
          ((malformed as FailureResult<RemoteDeleteResult>).failure
                  as ServerFailure)
              .code,
          'malformed_response',
        );
      },
    );

    test(
      'rejects non-HTTPS configured Dio base URLs at datasource construction',
      () {
        final insecureDio = Dio(BaseOptions(baseUrl: 'http://dummyjson.com'));
        expect(
          () => DummyJsonContactsRemoteDataSource(insecureDio),
          throwsArgumentError,
        );
        expect(
          () => createDioClient(baseUrl: 'http://dummyjson.com'),
          throwsArgumentError,
        );
      },
    );
  });
}
