import 'package:equatable/equatable.dart';

/// Synchronization state of a locally stored contact.
enum SyncStatus { synced, localOnly, pending, inFlight, failed }

/// Distinguishes contacts seeded from DummyJSON from contacts created locally.
enum ContactOrigin { remote, local }

/// Immutable domain entity representing a contact stored in the local source of truth.
class Contact extends Equatable {
  const Contact({
    required this.localId,
    this.remoteId,
    required this.origin,
    required this.firstName,
    this.lastName = '',
    required this.email,
    required this.phone,
    this.imageUrl,
    this.companyName,
    this.jobTitle,
    this.city,
    this.country,
    required this.syncStatus,
    this.lastSyncError,
    this.isDeleted = false,
    this.hasLocalOverride = false,
    required this.createdAt,
    required this.updatedAt,
  });

  final String localId;
  final int? remoteId;
  final ContactOrigin origin;
  final String firstName;
  final String lastName;
  final String email;
  final String phone;
  final String? imageUrl;
  final String? companyName;
  final String? jobTitle;
  final String? city;
  final String? country;
  final SyncStatus syncStatus;
  final String? lastSyncError;
  final bool isDeleted;
  final bool hasLocalOverride;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// Combined display name handling missing or blank [lastName] gracefully.
  String get fullName {
    final first = firstName.trim();
    final last = lastName.trim();
    if (first.isEmpty && last.isEmpty) {
      return email.trim().isNotEmpty ? email.trim() : 'Unnamed Contact';
    }
    if (last.isEmpty) return first;
    if (first.isEmpty) return last;
    return '$first $last';
  }

  /// Uppercase initials derived from the first Unicode scalar of [firstName]
  /// and [lastName], safe for empty or non-ASCII names.
  String get initials {
    final first = firstName.trim();
    final last = lastName.trim();
    final buffer = StringBuffer();
    if (first.isNotEmpty) {
      buffer.write(String.fromCharCode(first.runes.first).toUpperCase());
    }
    if (last.isNotEmpty) {
      buffer.write(String.fromCharCode(last.runes.first).toUpperCase());
    }
    if (buffer.isEmpty) {
      return '?';
    }
    return buffer.toString();
  }

  Contact copyWith({
    String? localId,
    int? remoteId,
    bool clearRemoteId = false,
    ContactOrigin? origin,
    String? firstName,
    String? lastName,
    String? email,
    String? phone,
    String? imageUrl,
    bool clearImageUrl = false,
    String? companyName,
    bool clearCompanyName = false,
    String? jobTitle,
    bool clearJobTitle = false,
    String? city,
    bool clearCity = false,
    String? country,
    bool clearCountry = false,
    SyncStatus? syncStatus,
    String? lastSyncError,
    bool clearLastSyncError = false,
    bool? isDeleted,
    bool? hasLocalOverride,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return Contact(
      localId: localId ?? this.localId,
      remoteId: clearRemoteId ? null : (remoteId ?? this.remoteId),
      origin: origin ?? this.origin,
      firstName: firstName ?? this.firstName,
      lastName: lastName ?? this.lastName,
      email: email ?? this.email,
      phone: phone ?? this.phone,
      imageUrl: clearImageUrl ? null : (imageUrl ?? this.imageUrl),
      companyName: clearCompanyName ? null : (companyName ?? this.companyName),
      jobTitle: clearJobTitle ? null : (jobTitle ?? this.jobTitle),
      city: clearCity ? null : (city ?? this.city),
      country: clearCountry ? null : (country ?? this.country),
      syncStatus: syncStatus ?? this.syncStatus,
      lastSyncError: clearLastSyncError
          ? null
          : (lastSyncError ?? this.lastSyncError),
      isDeleted: isDeleted ?? this.isDeleted,
      hasLocalOverride: hasLocalOverride ?? this.hasLocalOverride,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  @override
  List<Object?> get props => [
    localId,
    remoteId,
    origin,
    firstName,
    lastName,
    email,
    phone,
    imageUrl,
    companyName,
    jobTitle,
    city,
    country,
    syncStatus,
    lastSyncError,
    isDeleted,
    hasLocalOverride,
    createdAt,
    updatedAt,
  ];
}

/// Validated or raw user input value object for creating or editing a contact.
class ContactDraft extends Equatable {
  const ContactDraft({
    required this.firstName,
    this.lastName = '',
    this.email,
    this.phone,
    this.companyName,
    this.jobTitle,
    this.city,
    this.country,
  });

  final String firstName;
  final String lastName;
  final String? email;
  final String? phone;
  final String? companyName;
  final String? jobTitle;
  final String? city;
  final String? country;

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
