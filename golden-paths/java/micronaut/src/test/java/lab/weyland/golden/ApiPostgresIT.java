package lab.weyland.golden;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import io.micronaut.context.ApplicationContext;
import io.micronaut.runtime.server.EmbeddedServer;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import org.junit.jupiter.api.Test;

/**
 * Micronaut's own integration test (B263): its HTTP API with REAL Postgres behind it, across a restart. The
 * framework-neutral adapter tests are ItemsBackendsIT (a synced copy); this is the one part that is Micronaut's: the
 * wiring from routes through the @Factory's ItemStore bean (GOLDEN_DATABASE_URL selects Postgres) to the store.
 */
class ApiPostgresIT {
    static final HttpClient HTTP = HttpClient.newHttpClient();

    static EmbeddedServer start() {
        if (System.getenv().getOrDefault("GOLDEN_DATABASE_URL", "").isBlank()) {
            throw new IllegalStateException("integration tier: GOLDEN_DATABASE_URL is not set; refusing to run");
        }
        return ApplicationContext.run(EmbeddedServer.class, Map.of("micronaut.server.port", -1));
    }

    static HttpResponse<String> call(EmbeddedServer s, String method, String path, String json) throws Exception {
        return HTTP.send(HttpRequest.newBuilder(URI.create(s.getURL() + path)).header("Content-Type", "application/json")
                .method(method, json == null ? HttpRequest.BodyPublishers.noBody() : HttpRequest.BodyPublishers.ofString(json))
                .build(), HttpResponse.BodyHandlers.ofString());
    }

    /** The CI Postgres is shared by every path's tests, so the item can be on any page: walk them. */
    static boolean listed(EmbeddedServer s, String id) throws Exception {
        for (int offset = 0; ; offset += 100) {
            String page = call(s, "GET", "/items?limit=100&offset=" + offset, null).body();
            if (Pattern.compile("\"id\":" + id + "\\b").matcher(page).find()) {
                return true;
            }
            if (page.split("\"id\":", -1).length - 1 < 100) {
                return false;
            }
        }
    }

    @Test
    void theHttpApiRunsOnPostgresAndSurvivesARestart() throws Exception {
        String made;
        String id;
        try (EmbeddedServer s = start()) {
            HttpResponse<String> res = call(s, "POST", "/items", "{\"name\":\"micronaut-pg\",\"tags\":[\"x\"]}");
            assertEquals(201, res.statusCode(), res.body());
            made = res.body();
            Matcher m = Pattern.compile("\"id\":(\\d+)").matcher(made);
            assertTrue(m.find());
            id = m.group(1);
            assertEquals(made, call(s, "GET", "/items/" + id, null).body());
            assertTrue(listed(s, id), "item " + id + " is in a page of GET /items");
            assertTrue(call(s, "GET", "/items/999999999", null).body().contains("\"not_found\""));
        }
        try (EmbeddedServer again = start()) {                    // a new process's view: it was stored
            assertEquals(made, call(again, "GET", "/items/" + id, null).body());
        }
    }
}
