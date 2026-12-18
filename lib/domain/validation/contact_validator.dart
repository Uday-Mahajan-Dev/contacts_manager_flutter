import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/domain/entities/contact.dart';

/// Pure-Dart input normalization and validation rules enforced at UI and
/// repository boundaries.
class ContactValidator {
  const ContactValidator();

  static const int maxNameLength = 100;
  static const int maxEmailLength = 254;
  static const int maxOptionalTextLength = 120;
  static const int maxSearchQueryLength = 100;
  static const int minPhoneDigits = 7;
  static const int maxPhoneDigits = 15;

  static final RegExp _controlChars = RegExp(r'[\x00-\x1F\x7F]');
  static final RegExp _multiWhitespace = RegExp(r'\s+');
  static final RegExp _hasLetterOrDigit = RegExp(
    r'[\p{L}\p{N}]',
    unicode: true,
  );
  static final RegExp _emailPattern = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]{2,}$');
  static final RegExp _phoneAllowedChars = RegExp(r'^[+\d\s\-().]+$');
  static final RegExp _digitsOnly = RegExp(r'\d');

  /// Validates and normalizes all fields in [draft].
  ///
  /// Never includes raw PII values inside returned error messages.
  Result<ContactDraft> validateDraft(ContactDraft draft) {
    final normalizedFirst = _normalizeText(draft.firstName);
    final normalizedLast = _normalizeText(draft.lastName);
    final normalizedEmail = _normalizeNullableEmail(draft.email);
    final normalizedPhone = _normalizeNullable(draft.phone);
    final normalizedCompany = _normalizeNullable(draft.companyName);
    final normalizedJobTitle = _normalizeNullable(draft.jobTitle);
    final normalizedCity = _normalizeNullable(draft.city);
    final normalizedCountry = _normalizeNullable(draft.country);

    final errors = <String, String>{};

    final firstError = validateFirstName(normalizedFirst);
    if (firstError != null) errors['firstName'] = firstError;

    final lastError = validateLastName(normalizedLast);
    if (lastError != null) errors['lastName'] = lastError;

    final emailError = validateEmail(normalizedEmail);
    if (emailError != null) errors['email'] = emailError;

    final phoneError = validatePhone(normalizedPhone);
    if (phoneError != null) errors['phone'] = phoneError;

    final companyError = validateOptionalText(
      normalizedCompany,
      fieldLabel: 'Company',
    );
    if (companyError != null) errors['companyName'] = companyError;

    final jobError = validateOptionalText(
      normalizedJobTitle,
      fieldLabel: 'Job title',
    );
    if (jobError != null) errors['jobTitle'] = jobError;

    final cityError = validateOptionalText(normalizedCity, fieldLabel: 'City');
    if (cityError != null) errors['city'] = cityError;

    final countryError = validateOptionalText(
      normalizedCountry,
      fieldLabel: 'Country',
    );
    if (countryError != null) errors['country'] = countryError;

    if (errors.isNotEmpty) {
      return FailureResult(
        ValidationFailure(
          userMessage: 'Please correct the highlighted contact fields.',
          fieldErrors: errors,
        ),
      );
    }

    return Success(
      ContactDraft(
        firstName: normalizedFirst,
        lastName: normalizedLast,
        email: normalizedEmail,
        phone: normalizedPhone,
        companyName: normalizedCompany,
        jobTitle: normalizedJobTitle,
        city: normalizedCity,
        country: normalizedCountry,
      ),
    );
  }

  String? validateFirstName(String value) {
    final normalized = _normalizeText(value);
    if (normalized.isEmpty) {
      return 'Name is required.';
    }
    if (normalized.runes.length > maxNameLength) {
      return 'Name must be at most $maxNameLength characters.';
    }
    if (!_hasLetterOrDigit.hasMatch(normalized)) {
      return 'Name must contain at least one letter or number.';
    }
    return null;
  }

  String? validateLastName(String value) {
    final normalized = _normalizeText(value);
    if (normalized.isEmpty) {
      return null;
    }
    if (normalized.runes.length > maxNameLength) {
      return 'Last name must be at most $maxNameLength characters.';
    }
    if (!_hasLetterOrDigit.hasMatch(normalized)) {
      return 'Last name must contain at least one letter or number.';
    }
    return null;
  }

  String? validateEmail(String? value) {
    final normalized = _normalizeNullableEmail(value);
    if (normalized == null) {
      return null;
    }
    if (normalized.length > maxEmailLength) {
      return 'Email must be at most $maxEmailLength characters.';
    }
    if (!_emailPattern.hasMatch(normalized)) {
      return 'Enter a valid email address.';
    }
    final atIndex = normalized.indexOf('@');
    final localPart = normalized.substring(0, atIndex);
    final domain = normalized.substring(atIndex + 1);
    if (localPart.startsWith('.') ||
        localPart.endsWith('.') ||
        localPart.contains('..') ||
        domain.startsWith('.') ||
        domain.endsWith('.') ||
        domain.contains('..')) {
      return 'Enter a valid email address.';
    }
    return null;
  }

  String? validatePhone(String? value) {
    final normalized = _normalizeNullable(value);
    if (normalized == null) {
      return null;
    }
    if (!_phoneAllowedChars.hasMatch(normalized)) {
      return 'Phone may only contain digits, spaces, +, -, parentheses, and periods.';
    }
    final digitCount = _digitsOnly.allMatches(normalized).length;
    if (digitCount < minPhoneDigits || digitCount > maxPhoneDigits) {
      return 'Phone number must contain $minPhoneDigits to $maxPhoneDigits digits.';
    }
    return null;
  }

  String? validateOptionalText(String? value, {required String fieldLabel}) {
    final normalized = _normalizeNullable(value);
    if (normalized == null) {
      return null;
    }
    if (normalized.runes.length > maxOptionalTextLength) {
      return '$fieldLabel must be at most $maxOptionalTextLength characters.';
    }
    return null;
  }

  String normalizeSearchQuery(String raw) {
    final cleaned = _stripControlAndTrim(raw);
    if (cleaned.runes.length <= maxSearchQueryLength) {
      return cleaned;
    }
    return String.fromCharCodes(cleaned.runes.take(maxSearchQueryLength));
  }

  static String _stripControlAndTrim(String input) {
    return input.replaceAll(_controlChars, '').trim();
  }

  static String _normalizeText(String input) {
    return _stripControlAndTrim(input).replaceAll(_multiWhitespace, ' ');
  }

  static String? _normalizeNullable(String? input) {
    if (input == null) return null;
    final normalized = _normalizeText(input);
    return normalized.isEmpty ? null : normalized;
  }

  static String? _normalizeNullableEmail(String? input) {
    if (input == null) return null;
    final normalized = _stripControlAndTrim(input).toLowerCase();
    return normalized.isEmpty ? null : normalized;
  }
}
