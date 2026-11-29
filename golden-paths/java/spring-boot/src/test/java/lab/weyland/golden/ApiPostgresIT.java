package lab.weyland.golden;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import org.junit.jupiter.api.Test;
import org.springframework.boot.builder.SpringApplicationBuilder;
import org.springframework.boot.web.servlet.context.ServletWebServerApplicationContext;

/**
 * Spring Boot's own integration test (B263): its HTTP API with REAL Postgres behind it, across a restart. The
 * framework-neutral adapter tests are ItemsBackendsIT (a synced copy); this is the one part that is Spring's: the
 * wiring from routes through the ItemStore bean (App.itemStore: GOLDEN_DATABASE_URL selects Postgres) to the store.
 */
class ApiPostgresIT {
    static final HttpClient HTTP = HttpClient.newHttpClient();

    static ServletWebServerApplicationContext start() {
        if (System.getenv().getOrDefault("GOLDEN_DATABASE_URL", "").isBlank()) {
            throw new IllegalStateException("integration tier: GOLDEN_DATABASE_URL is not set; refusing to run");
        }
        return (ServletWebServerApplicationContext) new SpringApplicationBuilder(App.class).properties("server.port=0").run();
    }

    static HttpResponse<String> call(int port, String method, String path, String json) throws Exception {
        return HTTP.send(HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + port + path))
                .header("Content-Type", "application/json")
                .method(method, json == null ? HttpRequest.BodyPublishers.noBody() : HttpRequest.BodyPublishers.ofString(json))
                .build(), HttpResponse.BodyHandlers.ofString());
    }

    /** The CI Postgres is shared by every path's tests, so the item can be on any page: walk them. */
    static boolean listed(int port, String id) throws Exception {
        for (int offset = 0; ; offset += 100) {
            String page = call(port, "GET", "/items?limit=100&offset=" + offset, null).body();
            if (Pattern.compile("\"id\":" + id + "\\b").matcher(page).find()) {
                return true;
            }
            if (page.split("\"id\":", -1).length - 1 < 100) {    // a short page is the last one
                return false;
            }
        }
    }

    @Test
    void theHttpApiRunsOnPostgresAndSurvivesARestart() throws Exception {
        String made;
        String id;
        try (var ctx = start()) {
            int port = ctx.getWebServer().getPort();
            HttpResponse<String> res = call(port, "POST", "/items", "{\"name\":\"spring-pg\",\"tags\":[\"x\"]}");
            assertEquals(201, res.statusCode(), res.body());
            made = res.body();
            Matcher m = Pattern.compile("\"id\":(\\d+)").matcher(made);
            assertTrue(m.find());
            id = m.group(1);
            assertEquals(made, call(port, "GET", "/items/" + id, null).body());
            assertTrue(listed(port, id), "item " + id + " is in a page of GET /items");
            assertTrue(call(port, "GET", "/items/999999999", null).body().contains("\"not_found\""));
        }
        try (var again = start()) {                              // a new process's view: it was stored
            assertEquals(made, call(again.getWebServer().getPort(), "GET", "/items/" + id, null).body());
        }
    }
}
