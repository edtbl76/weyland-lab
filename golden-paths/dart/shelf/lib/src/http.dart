// The HTTP-side rules: the error envelope (C3), the request id and the access-log line (C4), the query and id rules
// (C2). A handler throws an ApiError; the middleware (app.dart) answers it. B268.
import 'dart:convert';
import 'dart:math';

import 'package:shelf/shelf.dart';

class ApiError implements Exception {
  ApiError(this.status, this.code, this.message, [this.fields = const []]);
  final int status;
  final String code;
  final String message;
  final List<Map<String, String>> fields;
  @override
  String toString() => '$code: $message';
}

Map<String, String> field(String name, String message) => {'field': name, 'message': message};
ApiError invalid(List<Map<String, String>> fields) => ApiError(422, 'validation_failed', 'the request is invalid', fields);
ApiError notFound(String message) => ApiError(404, 'not_found', message);
ApiError notReady() => ApiError(503, 'not_ready', 'the service is starting');
ApiError internal() => ApiError(500, 'internal', 'internal error');

Response jsonResponse(int status, Object value) =>
    Response(status, body: jsonEncode(value), headers: {'content-type': 'application/json'});

/// C3's one error shape: {"error": {code, message, request_id[, fields]}}.
Response envelope(ApiError e, String requestId) => jsonResponse(e.status, {
      'error': {
        'code': e.code,
        'message': e.message,
        'request_id': requestId,
        if (e.fields.isNotEmpty) 'fields': e.fields,
      }
    });

final _random = Random.secure();

/// The id to use: the one sent, or a new 32-hex one.
String requestId(String? sent) => sent != null && sent.isNotEmpty
    ? sent
    : List.generate(16, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();

/// C4's JSON access-log line, in the order every ecosystem writes it.
String accessLine(String method, String path, int status, String rid, Duration took) =>
    '{"method":${jsonEncode(method)},"path":${jsonEncode(path)},"status":$status,'
    '"request_id":${jsonEncode(rid)},"duration_ms":${(took.inMicroseconds / 1000).toStringAsFixed(3)}}';

/// C2's rule for a query parameter: the default when absent, else an int in [low, high] or a 422 naming it.
int intParam(Map<String, String> query, String name, int fallback, int low, int high) {
  final raw = query[name];
  if (raw == null) return fallback;
  final value = RegExp(r'^-?[0-9]{1,9}$').hasMatch(raw) ? int.parse(raw) : null;
  if (value == null) throw invalid([field(name, 'must be an integer')]);
  if (value < low || value > high) throw invalid([field(name, 'must be between $low and $high')]);
  return value;
}

/// C2's rule for the path id: a positive integer or a 422 naming it.
int itemId(String raw) {
  final value = RegExp(r'^[0-9]{1,9}$').hasMatch(raw) ? int.parse(raw) : 0;
  if (value < 1) throw invalid([field('id', 'must be a positive integer')]);
  return value;
}

/// C2: the body's rules (name: a string of 1-64 characters; tags: at most 5, each a string). Every failing field named.
({String name, List<String> tags}) itemBody(String raw) {
  final Object? body;
  try {
    body = jsonDecode(raw);
  } on FormatException {
    throw invalid([field('body', 'malformed JSON')]);
  }
  if (body is! Map<String, dynamic>) throw invalid([field('body', 'must be a JSON object')]);
  final fields = <Map<String, String>>[];
  final name = body['name'];
  // characters, not UTF-16 units: runes counts each code point once
  if (name is! String || name.runes.isEmpty || name.runes.length > 64) {
    fields.add(field('name', 'must be a string of 1-64 characters'));
  }
  final tags = body['tags'] ?? <dynamic>[];
  if (tags is! List<dynamic> || tags.length > 5 || tags.any((t) => t is! String)) {
    fields.add(field('tags', 'must be a list of at most 5 strings'));
  }
  if (fields.isNotEmpty) throw invalid(fields);
  return (name: name as String, tags: (tags as List<dynamic>).cast<String>());
}
