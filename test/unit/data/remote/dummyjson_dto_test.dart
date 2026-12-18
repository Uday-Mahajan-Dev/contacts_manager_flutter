import 'package:contacts_manager/data/mappers/contact_remote_mapper.dart';
import 'package:contacts_manager/data/remote/dtos/contact_dto.dart';
import 'package:contacts_manager/data/remote/dtos/users_page_dto.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('RemoteUserDto & UsersPageDto mapping', () {
    test(
      'parses valid user response and ignores disallowed sensitive fields',
      () {
        final json = <String, dynamic>{
          'id': 1,
          'firstName': 'Emily',
          'lastName': 'Johnson',
          'email': 'emily.johnson@x.dummyjson.com',
          'phone': '+81 965-431-3024',
          'image': 'https://dummyjson.com/icon/emilys/128',
          'password': 'emilyspass_secret',
          'ssn': '900-590-289',
          'ein': '977-175',
          'bank': {'cardNumber': '3693233511855044', 'iban': 'GB74'},
          'crypto': {'wallet': '0xabc'},
          'ip': '42.48.100.32',
          'macAddress': '47:fa:41:18:ec:eb',
          'company': {
            'department': 'Engineering',
            'name': 'Dooley, Kozey and Cronin',
            'title': 'Sales Manager',
          },
          'address': {
            'address': '626 Main Street',
            'city': 'Phoenix',
            'country': 'United States',
          },
        };

        final dto = RemoteUserDto.fromJsonValidated(json);
        expect(dto.id, 1);
        expect(dto.firstName, 'Emily');
        expect(dto.lastName, 'Johnson');
        expect(dto.email, 'emily.johnson@x.dummyjson.com');
        expect(dto.phone, '+81 965-431-3024');
        expect(dto.image, 'https://dummyjson.com/icon/emilys/128');
        expect(dto.company?.name, 'Dooley, Kozey and Cronin');
        expect(dto.company?.title, 'Sales Manager');
        expect(dto.address?.city, 'Phoenix');
        expect(dto.address?.country, 'United States');

        final serialized = dto.toJson();
        expect(serialized.containsKey('password'), isFalse);
        expect(serialized.containsKey('ssn'), isFalse);
        expect(serialized.containsKey('ein'), isFalse);
        expect(serialized.containsKey('bank'), isFalse);
        expect(serialized.containsKey('crypto'), isFalse);
        expect(serialized.containsKey('ip'), isFalse);
        expect(serialized.containsKey('macAddress'), isFalse);
      },
    );

    test(
      'handles optional, null, and missing fields gracefully via ContactRemoteMapper',
      () {
        final dto = RemoteUserDto.fromJsonValidated(const <String, dynamic>{
          'id': 12,
          'firstName': 'Cher',
          'lastName': null,
          'email': null,
          'phone': '',
          'image': 'http://insecure.example.com/avatar.png',
          'company': null,
          'address': <String, dynamic>{},
        });

        final companion = ContactRemoteMapper.toNewInsertCompanion(
          dto,
          localId: 'uuid-12',
          nowMillis: 1000,
        );

        expect(companion.localId.value, 'uuid-12');
        expect(companion.remoteId.value, 12);
        expect(companion.firstName.value, 'Cher');
        expect(companion.lastName.value, '');
        expect(companion.email.value, '');
        expect(companion.phone.value, '');
        // Non-HTTPS image URL must be dropped.
        expect(companion.imageUrl.value, isNull);
        expect(companion.companyName.value, isNull);
        expect(companion.city.value, isNull);
      },
    );

    test(
      'sanitizes javascript and malformed avatar URLs while preserving valid HTTPS URLs',
      () {
        expect(
          ContactRemoteMapper.sanitizeHttpsImageUrl(
            'https://dummyjson.com/icon/emilys/128',
          ),
          'https://dummyjson.com/icon/emilys/128',
        );
        expect(
          ContactRemoteMapper.sanitizeHttpsImageUrl('javascript:alert(1)'),
          isNull,
        );
        expect(
          ContactRemoteMapper.sanitizeHttpsImageUrl(
            'http://dummyjson.com/a.png',
          ),
          isNull,
        );
        expect(ContactRemoteMapper.sanitizeHttpsImageUrl('https://'), isNull);
      },
    );

    test('rejects malformed user and page payloads with FormatException', () {
      expect(
        () => RemoteUserDto.fromJsonValidated(const <String, dynamic>{
          'id': 'not-an-int',
          'firstName': 'Bad',
        }),
        throwsFormatException,
      );
      expect(
        () => RemoteUserDto.fromJsonValidated(const <String, dynamic>{
          'id': 0,
          'firstName': 'ZeroId',
        }),
        throwsFormatException,
      );
      expect(
        () => UsersPageDto.fromJsonValidated(const <String, dynamic>{
          'users': 'not-a-list',
          'total': 10,
          'skip': 0,
          'limit': 10,
        }),
        throwsFormatException,
      );
      expect(
        () => UsersPageDto.fromJsonValidated(const <String, dynamic>{
          'users': <dynamic>[],
          'total': -1,
          'skip': 0,
          'limit': 10,
        }),
        throwsFormatException,
      );
    });

    test('parses paginated and search responses cleanly', () {
      final page = UsersPageDto.fromJsonValidated(const <String, dynamic>{
        'users': [
          {
            'id': 1,
            'firstName': 'Emily',
            'lastName': 'Johnson',
            'email': 'emily@example.com',
            'phone': '+1 555-0100',
          },
          {
            'id': 2,
            'firstName': 'Michael',
            'lastName': 'Williams',
            'email': 'michael@example.com',
            'phone': '+1 555-0101',
          },
        ],
        'total': 208,
        'skip': 0,
        'limit': 2,
      });

      expect(page.users, hasLength(2));
      expect(page.total, 208);
      expect(page.skip, 0);
      expect(page.limit, 2);

      final search = UsersPageDto.fromJsonValidated(const <String, dynamic>{
        'users': [
          {
            'id': 1,
            'firstName': 'Emily',
            'email': 'emily@example.com',
            'phone': '+1 555-0100',
          },
        ],
        'total': 1,
        'skip': 0,
        'limit': 1,
      });
      expect(search.users.single.id, 1);
      expect(search.total, 1);
    });

    test('builds allowlisted write payload from ContactDraft', () {
      final payload = RemoteUserWritePayload.fromDraft(
        const ContactDraft(
          firstName: 'Alice',
          lastName: 'Cooper',
          email: 'alice@example.com',
          phone: '+1 555-0199',
          companyName: 'Acme',
          jobTitle: 'Architect',
          city: 'Austin',
          country: 'USA',
        ),
      ).toAllowlistedJson();

      expect(payload['firstName'], 'Alice');
      expect(payload['lastName'], 'Cooper');
      expect(payload['email'], 'alice@example.com');
      expect(payload['phone'], '+1 555-0199');
      expect(payload['company'], {'name': 'Acme', 'title': 'Architect'});
      expect(payload['address'], {'city': 'Austin', 'country': 'USA'});
      expect(payload.containsKey('localId'), isFalse);
      expect(payload.containsKey('password'), isFalse);
    });
  });
}
