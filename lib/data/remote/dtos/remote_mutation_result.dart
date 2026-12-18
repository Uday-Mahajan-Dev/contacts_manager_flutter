import 'package:contacts_manager/data/remote/dtos/contact_dto.dart';
import 'package:equatable/equatable.dart';

/// Typed response for `POST /users/add` capturing DummyJSON's simulated write semantics.
class RemoteCreateResult extends Equatable {
  const RemoteCreateResult({
    required this.user,
    required this.isSimulatedResponse,
  });

  final RemoteUserDto user;

  /// True when the remote endpoint simulates writes (e.g. DummyJSON repeatedly
  /// returning `id: 209` without durable server persistence).
  final bool isSimulatedResponse;

  @override
  List<Object?> get props => [user, isSimulatedResponse];
}

/// Typed response for `DELETE /users/{id}`.
class RemoteDeleteResult extends Equatable {
  const RemoteDeleteResult({
    required this.remoteId,
    required this.isDeleted,
    this.deletedOn,
  });

  final int remoteId;
  final bool isDeleted;
  final String? deletedOn;

  @override
  List<Object?> get props => [remoteId, isDeleted, deletedOn];
}

/// Outcome of reconciling a remote create response against local SQLite state.
enum RemoteCreateAssociation {
  remoteIdAssigned,
  keptLocalOnly,
  contactNotFound,
}
