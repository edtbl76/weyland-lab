// The handler (B268): shelf_router behind one Middleware in a Pipeline (C3, C4, C5, C11), built with the Runtime it
// serves (C7). Each route records its template in the response context, and a route that throws rethrows with the
// template attached, so a 404 for an unknown id is still counted under /items/{id}.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'http.dart';
import 'runtime.dart';
import 'settings.dart';

const _routeKey = 'golden.route';
const _ridKey = 'golden.rid';

/// A route's failure, carrying the route's template to the middleware.
class _RouteError implements Exception {
  _RouteError(this.template, this.error);
  final String template;
  final Object error;
}

/// A route handler that records its template ("/items/{id}": the label every ecosystem uses).
Handler _route(String template, FutureOr<Response> Function(Request) handle) => (Request req) async {
      try {
        return (await handle(req)).change(context: {_routeKey: template});
      } on Object catch (e) {
        throw _RouteError(template, e);
      }
    };

Handler buildHandler(Runtime rt) {
  final router = Router(notFoundHandler: (Request req) => throw notFound('no route for ${req.method} /${req.url.path}'));
  router.get('/health', _route('/health', (_) => jsonResponse(200, {'status': 'ok'})));
  router.get('/ready', _route('/ready', (_) {
    if (!rt.ready) throw notReady();
    return jsonResponse(200, {'status': 'ready'});
  }));
  router.get('/hello', _route('/hello', (_) {
    rt.metrics.hitHello();
    return jsonResponse(200, {'service': serviceName, 'message': rt.settings.greeting});
  }));
  router.get('/metrics', _route('/metrics', (_) {
    return Response.ok(rt.metrics.render(), headers: {'content-type': 'text/plain; version=0.0.4; charset=utf-8'});
  }));
  router.get('/items', _route('/items', (req) async {
    final query = req.url.queryParameters;
    final limit = intParam(query, 'limit', 20, 1, 100);
    final offset = intParam(query, 'offset', 0, 0, 2147483647);
    final items = await rt.store.list(limit, offset);
    return jsonResponse(200, {'items': [for (final i in items) i.toJson()], 'limit': limit, 'offset': offset});
  }));
  router.post('/items', _route('/items', (req) async {
    final body = itemBody(await req.readAsString());
    return jsonResponse(201, (await rt.store.create(body.name, body.tags)).toJson());
  }));
  router.get('/items/<id>', _route('/items/{id}', (req) async {
    final id = itemId(req.params['id']!);
    final found = await rt.store.get(id);
    if (found == null) throw notFound('item $id not found');
    return jsonResponse(200, found.toJson());
  }));
  // the tests' routes (GOLDEN_TEST_ROUTES=1): an unhandled error and an in-flight request
  router.get('/boom', _route('/boom', (_) {
    if (!rt.testRoutes) throw notFound('no route for GET /boom');
    throw StateError('secret detail');
  }));
  router.get('/slow', _route('/slow', (_) async {
    if (!rt.testRoutes) throw notFound('no route for GET /slow');
    final gate = Platform.environment['GOLDEN_SLOW_GATE']!;
    File('$gate/entered').createSync();
    while (!File('$gate/release').existsSync()) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    return jsonResponse(200, {'done': true});
  }));
  return const Pipeline().addMiddleware(_golden(rt)).addHandler(router.call);
}

/// C3 + C4 + C5 + C11 around every request.
Middleware _golden(Runtime rt) => (Handler inner) => (Request req) async {
      final watch = Stopwatch()..start();
      final rid = requestId(req.headers['x-request-id']);
      final span = rt.tracing?.start(req.method);
      var route = 'unmatched';
      Response resp;
      try {
        resp = await inner(req.change(context: {_ridKey: rid}));
        route = resp.context[_routeKey] as String? ?? route;
      } on Object catch (thrown) {
        var e = thrown;
        if (e is _RouteError) {
          route = e.template;
          e = e.error;
        }
        if (e is ApiError) {
          resp = envelope(e, rid);
        } else {
          rt.log(jsonEncode({'event': 'unhandled_error', 'request_id': rid, 'error': '$e'}));
          resp = envelope(internal(), rid);
        }
      }
      resp = resp.change(headers: {'x-request-id': rid});
      watch.stop();
      rt.metrics.observe(route, resp.statusCode, watch.elapsed);
      rt.log(accessLine(req.method, '/${req.url.path}', resp.statusCode, rid, watch.elapsed));
      if (span != null) rt.tracing!.end(span, req.method, route, resp.statusCode);
      return resp;
    };
