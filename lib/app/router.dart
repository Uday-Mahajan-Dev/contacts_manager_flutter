import 'package:contacts_manager/presentation/screens/bootstrap_home_screen.dart';
import 'package:go_router/go_router.dart';

/// Named route paths for declarative navigation.
abstract final class AppRoutes {
  static const String home = '/';
}

/// Builds the application's [GoRouter] tree.
GoRouter createAppRouter() {
  return GoRouter(
    initialLocation: AppRoutes.home,
    routes: [
      GoRoute(
        path: AppRoutes.home,
        name: 'home',
        builder: (context, state) => const BootstrapHomeScreen(),
      ),
    ],
  );
}

