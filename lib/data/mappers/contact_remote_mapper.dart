import 'package:contacts_manager/data/local/app_database.dart';
import 'package:contacts_manager/data/mappers/contact_local_mapper.dart';
import 'package:contacts_manager/data/remote/dtos/contact_dto.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:drift/drift.dart';

/// Maps DummyJSON [RemoteUserDto] payloads into Drift [ContactsTableCompanion]
/// values while enforcing URL sanitization and safe field defaults.
abstract final class ContactRemoteMapper {
  static ContactsTableCompanion toNewInsertCompanion(
    RemoteUserDto dto, {
    required String localId,
    required int nowMillis,
  }) {
    final first = _cleanRequiredOrFallback(dto.firstName, fallback: 'Unknown');
    final last = _cleanOptional(dto.lastName) ?? '';
    final email = _cleanOptional(dto.email) ?? '';
    final phone = _cleanOptional(dto.phone) ?? '';

    return ContactsTableCompanion.insert(
      localId: localId,
      remoteId: Value(dto.id),
      origin: ContactOrigin.remote.name,
      firstName: first,
      lastName: Value(last),
      email: email,
      phone: phone,
      imageUrl: Value(sanitizeHttpsImageUrl(dto.image)),
      companyName: Value(_cleanOptional(dto.company?.name)),
      jobTitle: Value(_cleanOptional(dto.company?.title)),
      city: Value(_cleanOptional(dto.address?.city)),
      country: Value(_cleanOptional(dto.address?.country)),
      syncStatus: Value(ContactLocalMapper.syncStatusToDb(SyncStatus.synced)),
      isDeleted: const Value(false),
      hasLocalOverride: const Value(false),
      createdAt: nowMillis,
      updatedAt: nowMillis,
    );
  }

  /// Builds an update companion for an unmodified remote-cached row, preserving
  /// local UUID identity, `remote_id`, `origin`, and `created_at`.
  static ContactsTableCompanion toRemoteRefreshCompanion(
    RemoteUserDto dto, {
    required int nowMillis,
  }) {
    return ContactsTableCompanion(
      firstName: Value(
        _cleanRequiredOrFallback(dto.firstName, fallback: 'Unknown'),
      ),
      lastName: Value(_cleanOptional(dto.lastName) ?? ''),
      email: Value(_cleanOptional(dto.email) ?? ''),
      phone: Value(_cleanOptional(dto.phone) ?? ''),
      imageUrl: Value(sanitizeHttpsImageUrl(dto.image)),
      companyName: Value(_cleanOptional(dto.company?.name)),
      jobTitle: Value(_cleanOptional(dto.company?.title)),
      city: Value(_cleanOptional(dto.address?.city)),
      country: Value(_cleanOptional(dto.address?.country)),
      updatedAt: Value(nowMillis),
    );
  }

  /// Permits only HTTPS URLs with a non-empty host for remote avatar images.
  static String? sanitizeHttpsImageUrl(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        !uri.hasScheme ||
        uri.scheme.toLowerCase() != 'https' ||
        uri.host.isEmpty) {
      return null;
    }
    return uri.toString();
  }

  static String _cleanRequiredOrFallback(
    String? raw, {
    required String fallback,
  }) {
    final cleaned = _cleanOptional(raw);
    return cleaned ?? fallback;
  }

  static String? _cleanOptional(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
