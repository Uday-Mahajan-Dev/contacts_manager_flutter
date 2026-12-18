import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/validation/contact_validator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const validator = ContactValidator();

  group('ContactValidator - firstName & lastName', () {
    test('accepts and normalizes leading/trailing and internal whitespace', () {
      final result = validator.validateDraft(
        const ContactDraft(
          firstName: '  Emily   Ann  ',
          lastName: '  Johnson  ',
          email: '  Emily.Johnson@Example.COM ',
          phone: ' +81 965-431-3024 ',
          companyName: '  Acme   Corp ',
        ),
      );

      expect(result, isA<Success<ContactDraft>>());
      final normalized = (result as Success<ContactDraft>).value;
      expect(normalized.firstName, 'Emily Ann');
      expect(normalized.lastName, 'Johnson');
      expect(normalized.email, 'emily.johnson@example.com');
      expect(normalized.phone, '+81 965-431-3024');
      expect(normalized.companyName, 'Acme Corp');
    });

    test(
      'supports Latin, Devanagari, Arabic, CJK, and supplementary Unicode scripts',
      () {
        const validNames = [
          'José María', // Latin with diacritics
          "O'Connor-Müller", // Latin with punctuation
          'अमित', // Devanagari
          'प्रिया', // Devanagari with virama & combining vowel signs
          'محمد', // Arabic
          'فاطمة', // Arabic
          '李明', // CJK BMP
          '山田太郎', // CJK BMP
          '𠮷野', // CJK Extension B supplementary plane (U+20BB7)
        ];

        for (final name in validNames) {
          expect(validator.validateFirstName(name), isNull, reason: name);
        }
      },
    );

    test('rejects missing, empty, or whitespace-only firstName', () {
      for (final badName in ['', '   ', '\t\n']) {
        final result = validator.validateDraft(
          ContactDraft(
            firstName: badName,
            email: 'valid@example.com',
            phone: '5551234567',
          ),
        );

        expect(result, isA<FailureResult<ContactDraft>>());
        final failure = (result as FailureResult<ContactDraft>).failure;
        expect(failure, isA<ValidationFailure>());
        expect(
          (failure as ValidationFailure).fieldErrors.containsKey('firstName'),
          isTrue,
        );
      }
    });

    test('rejects punctuation-only names and strips control characters', () {
      final punctuationOnly = validator.validateFirstName('---!!!');
      expect(punctuationOnly, isNotNull);

      final controlOnly = validator.validateFirstName('\x00\x07\x1F');
      expect(controlOnly, isNotNull);

      final withEmbeddedControl = validator.validateDraft(
        const ContactDraft(
          firstName: 'Alice\x00Bob',
          email: 'alice@example.com',
          phone: '5551234567',
        ),
      );
      expect(withEmbeddedControl, isA<Success<ContactDraft>>());
      expect(
        (withEmbeddedControl as Success<ContactDraft>).value.firstName,
        'AliceBob',
      );
    });

    test(
      'enforces boundary and over-maximum lengths for ASCII and supplementary Unicode',
      () {
        final max100Ascii = 'A' * 100;
        final over100Ascii = 'A' * 101;
        final max100Supp = '𠮷' * 100; // 100 runes, 200 UTF-16 code units
        final over100Supp = '𠮷' * 101; // 101 runes, 202 UTF-16 code units
        final max120Supp = '𠮷' * 120;
        final over120Supp = '𠮷' * 121;

        expect(validator.validateFirstName(max100Ascii), isNull);
        expect(validator.validateFirstName(over100Ascii), isNotNull);
        expect(validator.validateFirstName(max100Supp), isNull);
        expect(validator.validateFirstName(over100Supp), isNotNull);
        expect(validator.validateLastName(max100Ascii), isNull);
        expect(validator.validateLastName(over100Supp), isNotNull);
        expect(
          validator.validateOptionalText(max120Supp, fieldLabel: 'City'),
          isNull,
        );
        expect(
          validator.validateOptionalText(over120Supp, fieldLabel: 'City'),
          isNotNull,
        );
      },
    );
  });

  group('ContactValidator - email', () {
    test('accepts standard, plus-addressed, and subdomain emails', () {
      for (final valid in [
        'user@example.com',
        'first.last+tag@sub.domain.co.uk',
        'USER_123@x.dummyjson.com',
      ]) {
        expect(validator.validateEmail(valid), isNull, reason: valid);
      }
    });

    test(
      'rejects malformed, whitespace, local-part dot violations, and >254 char emails',
      () {
        final max254 = '${'a' * 245}@test.com';
        final tooLong255 = '${'a' * 246}@test.com';
        expect(validator.validateEmail(max254), isNull);
        expect(validator.validateEmail(tooLong255), isNotNull);

        for (final invalid in [
          'not-an-email',
          'missing@tld',
          'missing@.com',
          '@example.com',
          'two@@example.com',
          'space in@example.com',
          'bad@example.c',
          'bad@domain..com',
          '.leading@example.com',
          'trailing.@example.com',
          'double..dot@example.com',
        ]) {
          expect(validator.validateEmail(invalid), isNotNull, reason: invalid);
        }
      },
    );
  });

  group('ContactValidator - phone', () {
    test(
      'accepts international, dotted, and formatted phones with 7 to 15 digits',
      () {
        for (final valid in [
          '1234567',
          '+1 (555) 234-5678',
          '555.234.5678',
          '+81 965-431-3024',
          '0044 20 7946 0958',
          '123456789012345',
        ]) {
          expect(validator.validatePhone(valid), isNull, reason: valid);
        }
      },
    );

    test(
      'rejects alphabetic, too-short, too-long, and punctuation-only phones and documents period support',
      () {
        final alphaError = validator.validatePhone('+1-800-FLOWERS');
        expect(alphaError, contains('periods'));

        for (final invalid in [
          '123456',
          '1234567890123456',
          '+1-800-FLOWERS',
          '---()---',
          'abc1234567',
        ]) {
          expect(validator.validatePhone(invalid), isNotNull, reason: invalid);
        }
      },
    );
  });

  group('ContactValidator - optional email & phone normalization', () {
    test(
      'accepts blank or whitespace-only email and phone and normalizes them to null',
      () {
        final result = validator.validateDraft(
          const ContactDraft(firstName: 'Ada', email: '   \t ', phone: '  '),
        );
        expect(result, isA<Success<ContactDraft>>());
        final normalized = (result as Success<ContactDraft>).value;
        expect(normalized.email, isNull);
        expect(normalized.phone, isNull);
        expect(validator.validateEmail('   '), isNull);
        expect(validator.validatePhone('   '), isNull);
      },
    );
  });

  group('ContactValidator - search query normalization', () {
    test(
      'normalizes search query and truncates supplementary Unicode safely',
      () {
        expect(validator.normalizeSearchQuery('  emily \x00 '), 'emily');
        expect(validator.normalizeSearchQuery('a' * 150).runes.length, 100);

        // Odd offset before supplementary runes must not split a UTF-16 surrogate pair.
        final mixed = 'a${'𠮷' * 120}';
        final truncated = validator.normalizeSearchQuery(mixed);
        expect(truncated.runes.length, 100);
        expect(truncated, 'a${'𠮷' * 99}');
      },
    );
  });
}
