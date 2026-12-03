// C5 plus the minimal contract's hello counter, as Prometheus text exposition written by hand (the format is a few
// lines). B268.
const _buckets = [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0];

class _Histogram {
  final buckets = List<int>.filled(_buckets.length, 0);
  double sum = 0;
  int count = 0;
}

class Metrics {
  int hello = 0;
  final _requests = <String, Map<int, int>>{};
  final _latency = <String, _Histogram>{};

  void hitHello() => hello++;

  /// One request under its route template ("unmatched" when no route matched).
  void observe(String route, int status, Duration took) {
    final byStatus = _requests.putIfAbsent(route, () => {});
    byStatus[status] = (byStatus[status] ?? 0) + 1;
    final h = _latency.putIfAbsent(route, _Histogram.new);
    final seconds = took.inMicroseconds / 1e6;
    for (var i = 0; i < _buckets.length; i++) {
      if (seconds <= _buckets[i]) h.buckets[i]++;
    }
    h.sum += seconds;
    h.count++;
  }

  String render() {
    final out = StringBuffer()
      ..writeln('# HELP golden_hello_requests_total Calls to the demo /hello endpoint')
      ..writeln('# TYPE golden_hello_requests_total counter')
      ..writeln('golden_hello_requests_total $hello')
      ..writeln('# HELP http_requests_total HTTP requests by route template and status')
      ..writeln('# TYPE http_requests_total counter');
    for (final route in _requests.keys.toList()..sort()) {
      final byStatus = _requests[route]!;
      for (final status in byStatus.keys.toList()..sort()) {
        out.writeln('http_requests_total{route="$route",status="$status"} ${byStatus[status]}');
      }
    }
    out
      ..writeln('# HELP http_request_duration_seconds HTTP request latency by route template')
      ..writeln('# TYPE http_request_duration_seconds histogram');
    for (final route in _latency.keys.toList()..sort()) {
      final h = _latency[route]!;
      for (var i = 0; i < _buckets.length; i++) {
        out.writeln('http_request_duration_seconds_bucket{route="$route",le="${_buckets[i]}"} ${h.buckets[i]}');
      }
      out
        ..writeln('http_request_duration_seconds_bucket{route="$route",le="+Inf"} ${h.count}')
        ..writeln('http_request_duration_seconds_sum{route="$route"} ${h.sum}')
        ..writeln('http_request_duration_seconds_count{route="$route"} ${h.count}');
    }
    return out.toString();
  }
}
