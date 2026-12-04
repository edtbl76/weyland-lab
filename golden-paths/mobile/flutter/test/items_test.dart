// Adapted deep contract v2 (B270), Flutter: navigation, the form's field errors (its own validators and the backend's
// 422), and the loading, empty and error states, over the recorded CONTRACT FIXTURE. Widget level only: no emulator
// runs in CI, and no device test is claimed. The fixture stands in for the backend.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:golden_flutter/api.dart';
import 'package:golden_flutter/main.dart';
import 'package:golden_flutter/screens.dart';
import 'package:golden_flutter/store.dart';
import 'package:provider/provider.dart';

import 'support/fixture.dart';

const base = 'http://items.test';

Future<FixtureClient> pumpAt(WidgetTester tester, String route, {FixtureClient? client, bool settle = true}) async {
  final c = client ?? FixtureClient();
  await tester.pumpWidget(GoldenFlutterApp(api: ItemsApi(base, c), initialRoute: route));
  if (settle) await tester.pumpAndSettle();
  return c;
}

void main() {
  group('the list screen', () {
    testWidgets('shows a loading state, then the recorded items', (tester) async {
      final g = gate();
      await pumpAt(tester, '/items', client: FixtureClient(hold: g.hold), settle: false);
      await tester.pump();
      expect(find.text('Loading items…'), findsOneWidget);
      g.release();
      await tester.pumpAndSettle();
      expect(find.text('widget'), findsOneWidget);
      expect(find.text('gadget'), findsOneWidget);
      expect(find.text('Loading items…'), findsNothing);
    });

    testWidgets('shows the empty state for the recorded empty list', (tester) async {
      await pumpAt(tester, '/items', client: FixtureClient(empty: true));
      expect(find.text('No items yet.'), findsOneWidget);
    });

    testWidgets('renders the error envelope: its message, code and request id', (tester) async {
      await pumpAt(tester, '/items', client: FixtureClient(failList: 'invalid_query'));
      expect(find.text('the request is invalid'), findsOneWidget);
      expect(find.text('validation_failed · request fixture-invalid_query'), findsOneWidget);
    });

    testWidgets('a service that does not answer is an error state too, never a blank screen', (tester) async {
      await pumpAt(tester, '/items', client: FixtureClient(down: true));
      expect(find.textContaining('the items service did not answer'), findsOneWidget);
    });
  });

  group('the detail screen', () {
    testWidgets('reads its id from the route and renders the recorded item with its tags', (tester) async {
      final calls = await pumpAt(tester, '/items/1');
      expect(find.text('widget'), findsOneWidget);
      expect(find.text('blue'), findsOneWidget);
      expect(find.text('small'), findsOneWidget);
      expect(calls.calls.map((c) => c.url), ['$base/items/1']);
    });

    testWidgets('an item with no tags says so (the recorded second item, gadget)', (tester) async {
      final store = ItemStore(ItemsApi(base, FixtureClient()), '2')
        ..state = Ready(Item.fromJson(recordedBody('create_second')));
      await tester.pumpWidget(
        MaterialApp(
          home: ChangeNotifierProvider.value(value: store, child: const ItemDetailPage()),
        ),
      );
      expect(find.text('gadget'), findsOneWidget);
      expect(find.text('No tags.'), findsOneWidget);
    });

    testWidgets("renders the recorded 404's envelope for an unknown id", (tester) async {
      await pumpAt(tester, '/items/999');
      expect(find.text('item 999 not found'), findsOneWidget);
    });

    testWidgets('an unknown route is a not-found page, not a crash', (tester) async {
      await pumpAt(tester, '/nowhere');
      expect(find.text('No page at /nowhere.'), findsOneWidget);
    });
  });

  group('navigation', () {
    testWidgets('Home opens the list, and tapping an item opens its detail screen', (tester) async {
      final calls = await pumpAt(tester, '/');
      expect(find.text('hello, weyland'), findsOneWidget);
      await tester.tap(find.text('Items'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('widget'));
      await tester.pumpAndSettle();
      expect(find.text('blue'), findsOneWidget);
      expect(calls.calls.map((c) => c.url), ['$base/items?limit=20&offset=0', '$base/items/1']);
    });
  });

  group('the create form', () {
    testWidgets("its own validator rejects an empty name, and nothing is sent", (tester) async {
      final calls = await pumpAt(tester, '/items');
      await tester.tap(find.text('Create item'));
      await tester.pumpAndSettle();
      expect(find.text('Name is required'), findsOneWidget);
      expect(calls.calls.where((c) => c.method == 'POST'), isEmpty);
    });

    testWidgets("shows the recorded 422's field errors beside their fields", (tester) async {
      await pumpAt(tester, '/items');
      await tester.enterText(find.byKey(const Key('name')), 'widget');
      await tester.enterText(find.byKey(const Key('tags')), 'a, b, c, d, e, f');
      await tester.tap(find.text('Create item'));
      await tester.pumpAndSettle();
      final fields = (recordedBody('invalid_body')['error']['fields'] as List<dynamic>).cast<Map<String, dynamic>>();
      for (final f in fields) {
        expect(find.text(f['message'] as String), findsOneWidget);
      }
    });

    testWidgets('sends the name and parsed tags, then opens the created item', (tester) async {
      final calls = await pumpAt(tester, '/items');
      await tester.enterText(find.byKey(const Key('name')), 'widget');
      await tester.enterText(find.byKey(const Key('tags')), 'blue, small,');
      await tester.tap(find.text('Create item'));
      await tester.pumpAndSettle();
      expect(find.text('blue'), findsOneWidget);
      final post = calls.calls.singleWhere((c) => c.method == 'POST');
      expect(post.body, '{"name":"widget","tags":["blue","small"]}');
    });

    testWidgets('a service that does not answer leaves the form with the error shown', (tester) async {
      await pumpAt(tester, '/items', client: FixtureClient(down: true));
      await tester.enterText(find.byKey(const Key('name')), 'widget');
      await tester.tap(find.text('Create item'));
      await tester.pumpAndSettle();
      expect(find.textContaining('the items service did not answer'), findsNWidgets(2));
      expect(find.text('Create item'), findsOneWidget);
    });
  });

  group('the client', () {
    test('an error answer that is not the v2 envelope (a proxy HTML 502) is still an ApiError', () async {
      final html = ItemsApi(base, htmlClient(502));
      await expectLater(
        html.list(),
        throwsA(isA<ApiError>().having((e) => e.message, 'message', 'the items service answered 502')),
      );
    });

    test('parseTags trims, and drops empty entries', () {
      expect(parseTags(' a, b ,,c, '), ['a', 'b', 'c']);
    });
  });
}
