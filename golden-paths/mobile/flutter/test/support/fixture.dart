// TEST SUPPORT (B270): an http.Client that answers from the recorded CONTRACT FIXTURE (contract/items.json, recorded
// from the python/fastapi reference by scripts/record-frontend-contract-fixture.sh and synced from the frontends'
// shared contract). It stands in for the backend in widget tests: what the deep contract answers, never backend coverage.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// The recorded answers, by name: list, list_empty, item, create, not_found, invalid_body, invalid_query, ...
final Map<String, Map<String, dynamic>> recorded =
    ((jsonDecode(File('contract/items.json').readAsStringSync()) as Map<String, dynamic>)['responses']
            as Map<String, dynamic>)
        .cast<String, Map<String, dynamic>>();

/// The body of a recorded answer.
Map<String, dynamic> recordedBody(String name) => recorded[name]!['body'] as Map<String, dynamic>;

class RecordedCall {
  RecordedCall(this.method, this.url, this.body);
  final String method;
  final String url;
  final String body;
}

/// A fixture client. Routes: GET /items (list, or list_empty, or the named failList), GET /items/1 (item), any other id
/// (not_found), POST /items (create; invalid_body when the tags break the contract's limit of five). Records every call.
class FixtureClient extends MockClient {
  FixtureClient._(super.fn, this.calls);

  factory FixtureClient({bool empty = false, String? failList, bool down = false, Future<void>? hold}) {
    final calls = <RecordedCall>[];
    return FixtureClient._((request) async {
      calls.add(RecordedCall(request.method, request.url.toString(), request.body));
      if (hold != null) await hold;
      if (down) throw http.ClientException('Connection refused', request.url);
      final path = request.url.path;
      if (request.method == 'POST' && path == '/items') {
        final tags = (jsonDecode(request.body) as Map<String, dynamic>)['tags'] as List<dynamic>;
        return _answer(tags.length > 5 ? 'invalid_body' : 'create');
      }
      if (path == '/items') return _answer(failList ?? (empty ? 'list_empty' : 'list'));
      final id = RegExp(r'^/items/(.+)$').firstMatch(path)?.group(1);
      return _answer(id == '1' ? 'item' : 'not_found');
    }, calls);
  }

  final List<RecordedCall> calls;

  static http.Response _answer(String name) {
    final r = recorded[name]!;
    return http.Response(jsonEncode(r['body']), r['status'] as int, headers: {'content-type': 'application/json'});
  }
}

/// A future and its release, to hold a request open while a test looks at the loading state.
({Future<void> hold, void Function() release}) gate() {
  final c = Completer<void>();
  return (hold: c.future, release: c.complete);
}

/// A client whose every answer is a proxy's HTML error page, not the v2 envelope.
MockClient htmlClient(int status) => MockClient(
  (request) async => http.Response('<html>bad gateway</html>', status, headers: {'content-type': 'text/html'}),
);
