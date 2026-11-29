// GENERATED from golden-paths-shared/java/src/main/java/lab/weyland/golden/shared/V2Smoke.java by scripts/sync-golden-shared.sh: edit the source, not this copy.
package lab.weyland.golden.shared;

import java.io.FileDescriptor;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.PrintStream;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.Arrays;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * The deep contract v2 smoke sequence, framework-neutral (B263; the JVM twin of v2_smoke.py and v2-smoke.cjs).
 *
 * <p>Each path's .smoke runs {@code java -cp smoke lab.weyland.golden.shared.V2Smoke <server command...>}: it starts the
 * server, waits for /ready, then runs /hello, create -> get -> list -> 404 envelope -> 422 envelope -> X-Request-ID
 * echo. JDK only (java.net.http), so the Dockerfile compiles it on its own and the JRE image runs it. Exit 0 every
 * step held, 1 with the first failing step, 2 on bad usage.
 *
 * <p>SOURCE: golden-paths-shared/java/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
 */
public final class V2Smoke {
    private static final String BASE = "http://127.0.0.1:" + System.getenv().getOrDefault("PORT", "8080");
    private static final HttpClient HTTP = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(2)).build();
    private static final Pattern ID = Pattern.compile("\"id\"\\s*:\\s*(\\d+)");
    // A CLI's console output IS its result (the Job reads SMOKE OK / SMOKE FAIL), so it owns the process's streams
    // directly rather than through a logger.
    private static final PrintStream OUT = new PrintStream(new FileOutputStream(FileDescriptor.out), true, StandardCharsets.UTF_8);
    private static final PrintStream ERR = new PrintStream(new FileOutputStream(FileDescriptor.err), true, StandardCharsets.UTF_8);

    private V2Smoke() {
    }

    record Answer(int status, String body, String requestId) {
    }

    static Answer call(String method, String path, String json, String requestId) throws IOException, InterruptedException {
        HttpRequest.Builder req = HttpRequest.newBuilder(URI.create(BASE + path)).timeout(Duration.ofSeconds(5))
                .header("Content-Type", "application/json")
                .method(method, json == null ? HttpRequest.BodyPublishers.noBody() : HttpRequest.BodyPublishers.ofString(json));
        if (requestId != null) {
            req.header("X-Request-ID", requestId);
        }
        HttpResponse<String> res = HTTP.send(req.build(), HttpResponse.BodyHandlers.ofString());
        return new Answer(res.statusCode(), res.body(), res.headers().firstValue("X-Request-ID").orElse(null));
    }

    /** The deep contract v2 smoke: the first failing step, or null when every step holds. */
    static String sequence() throws IOException, InterruptedException {
        Answer hello = call("GET", "/hello", null, null);
        if (hello.status() != 200 || !hello.body().contains("\"hello, weyland\"")) {
            return "/hello returned " + hello.status() + " " + hello.body();
        }
        Answer made = call("POST", "/items", "{\"name\":\"smoke\",\"tags\":[\"v2\"]}", null);
        Matcher id = ID.matcher(made.body());
        if (made.status() != 201 || !made.body().contains("\"smoke\"") || !id.find()) {
            return "create returned " + made.status() + " " + made.body();
        }
        Answer got = call("GET", "/items/" + id.group(1), null, null);
        if (got.status() != 200 || !got.body().contains("\"smoke\"") || !got.body().contains("\"v2\"")) {
            return "get returned " + got.status() + " " + got.body();
        }
        Answer page = call("GET", "/items?limit=100", null, null);
        if (page.status() != 200 || !Pattern.compile("\"id\"\\s*:\\s*" + id.group(1) + "\\b").matcher(page.body()).find()) {
            return "list returned " + page.status() + " " + page.body();
        }
        Answer missing = call("GET", "/items/999999999", null, null);
        if (missing.status() != 404 || !missing.body().contains("\"not_found\"")) {
            return "unknown item returned " + missing.status() + " " + missing.body();
        }
        Answer invalid = call("POST", "/items", "{\"name\":\"\"}", null);
        if (invalid.status() != 422 || !invalid.body().contains("\"validation_failed\"")) {
            return "invalid body returned " + invalid.status() + " " + invalid.body();
        }
        Answer echoed = call("GET", "/health", null, "smoke-rid");
        if (!"smoke-rid".equals(echoed.requestId())) {
            return "X-Request-ID was not echoed (got " + echoed.requestId() + ")";
        }
        return null;
    }

    static String waitReady(Process server) throws InterruptedException {
        for (int i = 0; i < 120; i++) {                       // up to ~60 s: a JVM framework can be slow to start
            if (!server.isAlive()) {
                return "server exited during startup";
            }
            try {
                if (call("GET", "/ready", null, null).status() == 200) {
                    return null;
                }
            } catch (IOException notListeningYet) {
                // not listening yet
            }
            Thread.sleep(500);
        }
        return "/ready never became ready";
    }

    /** Start the server with {@code command}, run the sequence against it, stop it; the exit code. */
    static int run(String[] command) throws IOException, InterruptedException {
        Process server = new ProcessBuilder(command).inheritIO().start();
        try {
            String problem = waitReady(server);
            if (problem == null) {
                problem = sequence();
            }
            if (problem != null) {
                ERR.println("SMOKE FAIL: " + problem);
                return 1;
            }
            OUT.println("SMOKE OK: image serves — /ready, /hello and the deep contract v2 sequence");
            return 0;
        } finally {
            server.destroy();
            server.waitFor();
        }
    }

    public static void main(String[] args) throws IOException, InterruptedException {
        if (args.length == 0) {
            ERR.println("usage: java lab.weyland.golden.shared.V2Smoke <server command...>");
            System.exit(2);
        }
        System.exit(run(Arrays.copyOf(args, args.length)));
    }
}
