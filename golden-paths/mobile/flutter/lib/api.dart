// The deep contract's /items, as the Flutter client calls it (B270): the types, the v2 error envelope, and a client
// over an injected http.Client, so the widget tests hand it the recorded contract fixture instead of a network.
// It mirrors the frontends' TypeScript client (golden-paths-shared/frontend/contract/api.ts).
import 'dart:convert';

import 'package:http/http.dart' as http;

class Item {
  const Item({required this.id, required this.name, required this.tags});

  factory Item.fromJson(Map<String, dynamic> json) =>
      Item(id: json['id'] as int, name: json['name'] as String, tags: (json['tags'] as List<dynamic>).cast<String>());

  final int id;
  final String name;
  final List<String> tags;
}

class ItemPage {
  const ItemPage({required this.items, required this.limit, required this.offset});

  factory ItemPage.fromJson(Map<String, dynamic> json) => ItemPage(
    items: (json['items'] as List<dynamic>).map((e) => Item.fromJson(e as Map<String, dynamic>)).toList(),
    limit: json['limit'] as int,
    offset: json['offset'] as int,
  );

  final List<Item> items;
  final int limit;
  final int offset;
}

/// The v2 error envelope (C3) as an exception. A network failure or a non-envelope answer is one too, so a screen
/// renders every failure the same way.
class ApiError implements Exception {
  ApiError(this.status, {required this.code, required this.message, this.requestId = '', this.fields = const {}});

  final int status;
  final String code;
  final String message;
  final String requestId;

  /// A 422's per-field messages, by field name.
  final Map<String, String> fields;
}

/// The /items client. [base] is the deep-contract service's URL (GOLDEN_API_URL, given at build time).
class ItemsApi {
  ItemsApi(this.base, this._client);

  final String base;
  final http.Client _client;

  Future<ItemPage> list({int limit = 20, int offset = 0}) async =>
      ItemPage.fromJson(await _call(() => _client.get(Uri.parse('$base/items?limit=$limit&offset=$offset'))));

  Future<Item> get(String id) async =>
      Item.fromJson(await _call(() => _client.get(Uri.parse('$base/items/${Uri.encodeComponent(id)}'))));

  Future<Item> create(String name, List<String> tags) async => Item.fromJson(
    await _call(
      () => _client.post(
        Uri.parse('$base/items'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({'name': name, 'tags': tags}),
      ),
    ),
  );

  Future<Map<String, dynamic>> _call(Future<http.Response> Function() send) async {
    final http.Response res;
    try {
      res = await send();
    } on Exception catch (e) {
      throw ApiError(0, code: 'unavailable', message: 'the items service did not answer ($e)');
    }
    Object? body;
    try {
      body = jsonDecode(res.body);
    } on FormatException {
      body = null;
    }
    if (res.statusCode < 400 && body is Map<String, dynamic>) return body;
    final error = body is Map<String, dynamic> ? body['error'] : null;
    if (error is Map<String, dynamic> && error['code'] is String && error['message'] is String) {
      throw ApiError(
        res.statusCode,
        code: error['code'] as String,
        message: error['message'] as String,
        requestId: (error['request_id'] as String?) ?? '',
        fields: {
          for (final f in (error['fields'] as List<dynamic>? ?? const []).cast<Map<String, dynamic>>())
            f['field'] as String: f['message'] as String,
        },
      );
    }
    throw ApiError(res.statusCode, code: 'unavailable', message: 'the items service answered ${res.statusCode}');
  }
}

/// "a, b ,c" -> ["a", "b", "c"]: the form's one tags field.
List<String> parseTags(String text) => text.split(',').map((t) => t.trim()).where((t) => t.isNotEmpty).toList();
