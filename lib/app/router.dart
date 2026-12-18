import 'package:contacts_manager/presentation/screens/contact_detail_screen.dart';
import 'package:contacts_manager/presentation/screens/contact_form_screen.dart';
import 'package:contacts_manager/presentation/screens/contacts_list_screen.dart';
import 'package:go_router/go_router.dart';

/// Named route paths for declarative navigation.
abstract final class AppRoutes {
  static const String home = '/';
  static const String contactNew = '/contacts/new';
  static const String contactDetail = '/contacts/:localId';
  static const String contactEdit = '/contacts/:localId/edit';

  static String contactDetailPath(String localId) =>
      '/contacts/${Uri.encodeComponent(localId)}';

  static String contactEditPath(String localId) =>
      '/contacts/${Uri.encodeComponent(localId)}/edit';
}

/// Builds the application's [GoRouter] tree.
GoRouter createAppRouter() {
  return GoRouter(
    initialLocation: AppRoutes.home,
    routes: [
      GoRoute(
        path: AppRoutes.home,
        name: 'home',
        builder: (context, state) => const ContactsListScreen(),
      ),
      GoRoute(
        path: AppRoutes.contactNew,
        name: 'contactNew',
        builder: (context, state) => const ContactFormScreen(),
      ),
      GoRoute(
        path: AppRoutes.contactDetail,
        name: 'contactDetail',
        builder: (context, state) => ContactDetailScreen(
          contactLocalId: state.pathParameters['localId'] ?? '',
        ),
      ),
      GoRoute(
        path: AppRoutes.contactEdit,
        name: 'contactEdit',
        builder: (context, state) => ContactFormScreen(
          contactLocalId: state.pathParameters['localId'] ?? '',
        ),
      ),
    ],
  );
}
