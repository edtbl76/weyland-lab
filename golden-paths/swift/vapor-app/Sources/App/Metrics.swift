// C5 plus the minimal contract's hello counter, as Prometheus text exposition written by hand (the format is a few
// lines). B268.
import Foundation

private let buckets: [Double] = [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10]

public final class Metrics: @unchecked Sendable {
    private struct Histogram {
        var buckets = [Int](repeating: 0, count: 11)
        var sum = 0.0
        var count = 0
    }

    private let lock = NSLock()
    private var hello = 0
    private var requests: [String: [Int: Int]] = [:]
    private var latency: [String: Histogram] = [:]

    func hitHello() {
        lock.lock()
        hello += 1
        lock.unlock()
    }

    /// One request under its route template ("unmatched" when no route matched).
    func observe(route: String, status: Int, seconds: Double) {
        lock.lock()
        defer { lock.unlock() }
        requests[route, default: [:]][status, default: 0] += 1
        var h = latency[route] ?? Histogram()
        for (i, le) in buckets.enumerated() where seconds <= le { h.buckets[i] += 1 }
        h.sum += seconds
        h.count += 1
        latency[route] = h
    }

    func render() -> String {
        lock.lock()
        defer { lock.unlock() }
        var out = [
            "# HELP golden_hello_requests_total Calls to the demo /hello endpoint",
            "# TYPE golden_hello_requests_total counter", "golden_hello_requests_total \(hello)",
            "# HELP http_requests_total HTTP requests by route template and status",
            "# TYPE http_requests_total counter",
        ]
        for route in requests.keys.sorted() {
            for (status, n) in requests[route]!.sorted(by: { $0.key < $1.key }) {
                out.append("http_requests_total{route=\"\(route)\",status=\"\(status)\"} \(n)")
            }
        }
        out.append("# HELP http_request_duration_seconds HTTP request latency by route template")
        out.append("# TYPE http_request_duration_seconds histogram")
        for route in latency.keys.sorted() {
            let h = latency[route]!
            for (i, le) in buckets.enumerated() {
                out.append("http_request_duration_seconds_bucket{route=\"\(route)\",le=\"\(le)\"} \(h.buckets[i])")
            }
            out.append("http_request_duration_seconds_bucket{route=\"\(route)\",le=\"+Inf\"} \(h.count)")
            out.append("http_request_duration_seconds_sum{route=\"\(route)\"} \(h.sum)")
            out.append("http_request_duration_seconds_count{route=\"\(route)\"} \(h.count)")
        }
        return out.joined(separator: "\n") + "\n"
    }
}
