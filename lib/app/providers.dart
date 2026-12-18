import 'dart:async';

import 'package:contacts_manager/app/router.dart';
import 'package:contacts_manager/core/network/connectivity_service.dart';
import 'package:contacts_manager/core/network/dio_client.dart';
import 'package:contacts_manager/core/utils/clock.dart';
import 'package:contacts_manager/data/local/app_database.dart';
import 'package:contacts_manager/data/local/daos/contacts_dao.dart';
import 'package:contacts_manager/data/local/daos/sync_queue_dao.dart';
import 'package:contacts_manager/data/remote/contacts_remote_datasource.dart';
import 'package:contacts_manager/data/repositories/contact_repository_impl.dart';
import 'package:contacts_manager/data/sync/sync_engine.dart';
import 'package:contacts_manager/domain/repositories/contact_repository.dart';
import 'package:contacts_manager/domain/usecases/delete_contact_usecase.dart';
import 'package:contacts_manager/domain/usecases/load_contacts_page_usecase.dart';
import 'package:contacts_manager/domain/usecases/save_contact_usecase.dart';
import 'package:contacts_manager/domain/usecases/search_contacts_usecase.dart';
import 'package:contacts_manager/domain/usecases/sync_pending_operations_usecase.dart';
import 'package:contacts_manager/domain/usecases/watch_contact_by_id_usecase.dart';
import 'package:contacts_manager/domain/usecases/watch_contacts_usecase.dart';
import 'package:contacts_manager/domain/validation/contact_validator.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// Provides UTC wall-clock time (overridable in tests).
final clockProvider = Provider<Clock>((ref) => const SystemClock());

/// Provides domain input normalization and validation rules.
final contactValidatorProvider = Provider<ContactValidator>((ref) {
  return const ContactValidator();
});

/// Provides the single local SQLite [AppDatabase] instance via DI.
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});

/// Provides [ContactsDao] backed by the injected [AppDatabase].
final contactsDaoProvider = Provider<ContactsDao>((ref) {
  return ref.watch(appDatabaseProvider).contactsDao;
});

/// Provides [SyncQueueDao] backed by the injected [AppDatabase].
final syncQueueDaoProvider = Provider<SyncQueueDao>((ref) {
  return ref.watch(appDatabaseProvider).syncQueueDao;
});

/// Provides the DummyJSON HTTPS remote data source.
final contactsRemoteDataSourceProvider = Provider<ContactsRemoteDataSource>((
  ref,
) {
  return DummyJsonContactsRemoteDataSource(ref.watch(dioProvider));
});

/// Provides the local-first [ContactRepository] implementation.
final contactRepositoryProvider = Provider<ContactRepository>((ref) {
  return ContactRepositoryImpl(
    database: ref.watch(appDatabaseProvider),
    contactsDao: ref.watch(contactsDaoProvider),
    syncQueueDao: ref.watch(syncQueueDaoProvider),
    validator: ref.watch(contactValidatorProvider),
    clock: ref.watch(clockProvider),
    remoteDataSource: ref.watch(contactsRemoteDataSourceProvider),
  );
});

/// Provides the persistent offline-first [SyncRepository] engine.
final syncRepositoryProvider = Provider<SyncRepository>((ref) {
  final engine = SyncEngine(
    database: ref.watch(appDatabaseProvider),
    contactsDao: ref.watch(contactsDaoProvider),
    syncQueueDao: ref.watch(syncQueueDaoProvider),
    remoteDataSource: ref.watch(contactsRemoteDataSourceProvider),
    connectivityService: ref.watch(connectivityServiceProvider),
    clock: ref.watch(clockProvider),
  );
  engine.start();
  ref.onDispose(engine.dispose);
  return engine;
});

/// Provides OS network transport monitoring (overridable in tests).
final connectivityServiceProvider = Provider<ConnectivityService>((ref) {
  return ConnectivityPlusService();
});

/// Streams whether an OS network transport (Wi-Fi/cellular) is currently active.
///
/// Transport presence is only a local hint and never guarantees internet or
/// API reachability; HTTP failures are surfaced independently.
final connectivityStatusProvider = StreamProvider<bool>((ref) {
  final service = ref.watch(connectivityServiceProvider);
  final controller = StreamController<bool>();
  var receivedStreamEvent = false;

  Future<void> emitInitial() async {
    try {
      final hasTransport = await service.hasNetworkTransport();
      if (!controller.isClosed && !receivedStreamEvent) {
        controller.add(hasTransport);
      }
    } catch (_) {
      if (!controller.isClosed && !receivedStreamEvent) {
        controller.add(false);
      }
    }
  }

  final subscription = service.onConnectivityChanged.listen(
    (hasTransport) {
      receivedStreamEvent = true;
      if (!controller.isClosed) {
        controller.add(hasTransport);
      }
    },
    onError: (Object error, StackTrace stackTrace) {
      receivedStreamEvent = true;
      if (!controller.isClosed) {
        controller.add(false);
      }
    },
  );

  unawaited(emitInitial());

  ref.onDispose(() async {
    await subscription.cancel();
    await controller.close();
  });

  return controller.stream.distinct();
});

/// Provides [WatchContactsUseCase] wired to [contactRepositoryProvider].
final watchContactsUseCaseProvider = Provider<WatchContactsUseCase>((ref) {
  return WatchContactsUseCase(
    ref.watch(contactRepositoryProvider),
    ref.watch(contactValidatorProvider),
  );
});

/// Provides [WatchContactByIdUseCase] wired to [contactRepositoryProvider].
final watchContactByIdUseCaseProvider = Provider<WatchContactByIdUseCase>((
  ref,
) {
  return WatchContactByIdUseCase(ref.watch(contactRepositoryProvider));
});

/// Provides [LoadContactsPageUseCase] wired to [contactRepositoryProvider].
final loadContactsPageUseCaseProvider = Provider<LoadContactsPageUseCase>((
  ref,
) {
  return LoadContactsPageUseCase(ref.watch(contactRepositoryProvider));
});

/// Provides [SearchContactsUseCase] wired to [contactRepositoryProvider].
final searchContactsUseCaseProvider = Provider<SearchContactsUseCase>((ref) {
  return SearchContactsUseCase(
    ref.watch(contactRepositoryProvider),
    ref.watch(contactValidatorProvider),
  );
});

/// Provides [SaveContactUseCase] wired to [contactRepositoryProvider].
final saveContactUseCaseProvider = Provider<SaveContactUseCase>((ref) {
  return SaveContactUseCase(
    ref.watch(contactRepositoryProvider),
    ref.watch(contactValidatorProvider),
  );
});

/// Provides [DeleteContactUseCase] wired to [contactRepositoryProvider].
final deleteContactUseCaseProvider = Provider<DeleteContactUseCase>((ref) {
  return DeleteContactUseCase(ref.watch(contactRepositoryProvider));
});

/// Provides [SyncPendingOperationsUseCase] wired to [syncRepositoryProvider].
final syncPendingOperationsUseCaseProvider =
    Provider<SyncPendingOperationsUseCase>((ref) {
      return SyncPendingOperationsUseCase(ref.watch(syncRepositoryProvider));
    });

/// Provides the hardened HTTPS-only [Dio] client.
final dioProvider = Provider<Dio>((ref) {
  final dio = createDioClient();
  ref.onDispose(dio.close);
  return dio;
});

/// Provides the application's declarative [GoRouter] instance.
final appRouterProvider = Provider<GoRouter>((ref) {
  final router = createAppRouter();
  ref.onDispose(router.dispose);
  return router;
});
