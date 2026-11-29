package lab.weyland.golden;

import static io.restassured.RestAssured.given;
import static org.hamcrest.Matchers.equalTo;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import io.quarkus.test.junit.QuarkusTest;
import io.restassured.http.ContentType;
import java.util.List;
import java.util.Map;
import lab.weyland.golden.shared.Item;
import lab.weyland.golden.shared.PostgresItemStore;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;

/**
 * Quarkus's own integration test (B263): its HTTP API with REAL Postgres behind it, through the CDI producer that
 * selects Postgres from GOLDEN_DATABASE_URL (no test alternative is enabled here); a fresh connection then reads the
 * item back, as a restarted service would. A @QuarkusTest, not @QuarkusIntegrationTest: the packaged app does not
 * carry the integration clients (provided scope, by design), so it cannot start with a backend configured.
 * The framework-neutral adapter tests are ItemsBackendsIT (a synced copy).
 */
@QuarkusTest
class ApiPostgresIT {

    @BeforeAll
    static void postgresIsConfigured() {
        if (System.getenv().getOrDefault("GOLDEN_DATABASE_URL", "").isBlank()) {
            throw new IllegalStateException("integration tier: GOLDEN_DATABASE_URL is not set; refusing to run");
        }
    }

    /** The CI Postgres is shared by every path's tests, so the item can be on any page: walk them. */
    static boolean listed(long id) {
        for (int offset = 0; ; offset += 100) {
            List<Integer> ids = given().get("/items?limit=100&offset=" + offset).then().statusCode(200)
                    .extract().jsonPath().getList("items.id", Integer.class);
            if (ids.contains((int) id)) {
                return true;
            }
            if (ids.size() < 100) {
                return false;
            }
        }
    }

    @Test
    void theHttpApiRunsOnPostgresAndTheItemIsStored() {
        Map<String, Object> made = given().contentType(ContentType.JSON).body("{\"name\":\"quarkus-pg\",\"tags\":[\"x\"]}")
                .post("/items").then().statusCode(201).extract().jsonPath().getMap("");
        long id = ((Number) made.get("id")).longValue();
        given().get("/items/" + id).then().statusCode(200).body("name", equalTo("quarkus-pg"));
        assertTrue(listed(id), "item " + id + " is in a page of GET /items");
        given().get("/items/999999999").then().statusCode(404).body("error.code", equalTo("not_found"));
        try (PostgresItemStore fresh = new PostgresItemStore(System.getenv("GOLDEN_DATABASE_URL"))) {
            fresh.open();
            assertEquals(new Item(id, "quarkus-pg", List.of("x")), fresh.get(id).orElseThrow());
        }
    }
}
