// Golden path — MOBILE Flutter client (B164; adapted deep contract v2, B270). A cross-platform Flutter CLIENT of the
// deep-contract items service: Navigator routes (/, /items, /items/<id>), a Form with validators, provider stores for
// the loading, empty and error states, and widget tests over the recorded contract fixture. It exposes NO HTTP
// endpoints (a mobile app is a client, not a service), so there is no Dockerfile and no run-to-completion Job.
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

import 'api.dart';
import 'screens.dart';
import 'store.dart';

export 'screens.dart' show greeting, serviceName;

/// The deep-contract service's URL, given at build time: `flutter build web --dart-define=GOLDEN_API_URL=...`.
const String apiUrl = String.fromEnvironment('GOLDEN_API_URL');

void main() => runApp(GoldenFlutterApp(api: ItemsApi(apiUrl, http.Client())));

class GoldenFlutterApp extends StatelessWidget {
  const GoldenFlutterApp({super.key, required this.api, this.initialRoute = '/'});

  final ItemsApi api;
  final String initialRoute;

  @override
  Widget build(BuildContext context) {
    return Provider<ItemsApi>.value(
      value: api,
      child: MaterialApp(
        title: serviceName,
        debugShowCheckedModeBanner: false,
        theme: ThemeData(useMaterial3: true, colorSchemeSeed: const Color(0xFF0175C2)),
        initialRoute: initialRoute,
        // Deep links open the screen alone, not the stack of routes their path names.
        onGenerateInitialRoutes: (name) => [_route(RouteSettings(name: name))],
        onGenerateRoute: _route,
      ),
    );
  }

  Route<void> _route(RouteSettings settings) {
    final name = settings.name ?? '/';
    final Widget page;
    if (name == '/') {
      page = const HomePage();
    } else if (name == '/items') {
      page = ChangeNotifierProvider(create: (_) => ItemsStore(api)..load(), child: const ItemsPage());
    } else if (RegExp(r'^/items/([^/]+)$').firstMatch(name) case final m?) {
      page = ChangeNotifierProvider(create: (_) => ItemStore(api, m.group(1)!)..load(), child: const ItemDetailPage());
    } else {
      page = NotFoundPage(name);
    }
    return MaterialPageRoute(settings: settings, builder: (_) => page);
  }
}
