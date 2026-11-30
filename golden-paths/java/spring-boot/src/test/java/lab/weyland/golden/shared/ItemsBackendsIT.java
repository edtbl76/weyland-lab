// GENERATED from golden-paths-shared/java/src/test/java/lab/weyland/golden/shared/ItemsBackendsIT.java by scripts/sync-golden-shared.sh: edit the source, not this copy.
package lab.weyland.golden.shared;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Properties;
import java.util.UUID;
import org.apache.kafka.clients.consumer.ConsumerConfig;
import org.apache.kafka.clients.consumer.ConsumerRecord;
import org.apache.kafka.clients.consumer.KafkaConsumer;
import org.apache.kafka.common.serialization.StringDeserializer;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;

/**
 * Deep contract v2, integration tier: the framework-neutral adapters against REAL Postgres, Valkey, Redpanda and MinIO
 * (B263). Each path also has its own test of its HTTP API on Postgres (ApiPostgresIT).
 *
 * <p>Named *IT, never *Test: Surefire's default includes are *Test, so the unit lane never runs these; the
 * integration-jvm CI step names them explicitly. A missing backend setting FAILS the run: never "passed".
 *
 * <p>SOURCE: golden-paths-shared/java/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
 */
class ItemsBackendsIT {
    static final String KAFKA = "GOLDEN_KAFKA_BOOTSTRAP";
    static final String DATABASE = "GOLDEN_DATABASE_URL";
    static final List<String> REQUIRED = List.of(DATABASE, "GOLDEN_VALKEY_URL", KAFKA,
            "GOLDEN_S3_ENDPOINT", "GOLDEN_S3_ACCESS_KEY", "GOLDEN_S3_SECRET_KEY");
    static final Map<String, String> ENV = System.getenv();

    @BeforeAll
    static void backendsAreConfigured() {
        List<String> missing = REQUIRED.stream().filter(k -> ENV.getOrDefault(k, "").isBlank()).toList();
        if (!missing.isEmpty()) {
            throw new IllegalStateException("integration tier: backend settings missing " + missing
                    + "; refusing to run (an unchecked backend is never 'passed')");
        }
    }

    static PostgresItemStore postgres() {
        return new PostgresItemStore(ENV.get(DATABASE));
    }

    @Test
    void postgresStoresItemsAcrossAReopen() {
        Item made;
        try (PostgresItemStore store = postgres()) {
            store.open();
            made = store.create("pg-item", List.of("x"));
            assertEquals(made, store.get(made.id()).orElseThrow());
            assertTrue(store.list(1000, 0).contains(made));
        }
        try (PostgresItemStore reopened = postgres()) {
            reopened.open();
            assertEquals(made, reopened.get(made.id()).orElseThrow());
        }
    }

    @Test
    void valkeyServesTheSecondRead() {
        try (CachedItemStore store = new CachedItemStore(postgres(), ENV.get("GOLDEN_VALKEY_URL"))) {
            store.open();
            Item made = store.create("cached", List.of("a", "b"));
            assertEquals(made, store.get(made.id()).orElseThrow());
            assertEquals(0, store.hits());                       // first read: Postgres, then cached
            assertEquals(made, store.get(made.id()).orElseThrow());
            assertEquals(1, store.hits());                       // second read: Valkey
        }
    }

    @Test
    void redpandaReceivesItemCreated() {
        String topic = "items-" + UUID.randomUUID().toString().substring(0, 8);
        Item made;
        try (EventingItemStore store = new EventingItemStore(postgres(), ENV.get(KAFKA), topic)) {
            store.open();
            made = store.create("evented", List.of("q\"uote"));
        }
        Properties props = new Properties();
        props.put(ConsumerConfig.BOOTSTRAP_SERVERS_CONFIG, ENV.get(KAFKA));
        props.put(ConsumerConfig.GROUP_ID_CONFIG, topic);
        props.put(ConsumerConfig.AUTO_OFFSET_RESET_CONFIG, "earliest");
        try (KafkaConsumer<String, String> consumer = new KafkaConsumer<>(props, new StringDeserializer(), new StringDeserializer())) {
            consumer.subscribe(List.of(topic));
            String value = null;
            for (int i = 0; i < 30 && value == null; i++) {
                for (ConsumerRecord<String, String> r : consumer.poll(Duration.ofSeconds(1))) {
                    value = r.value();
                }
            }
            assertEquals("{\"type\":\"item.created\",\"item\":" + made.toJson() + "}", value, "no item.created event arrived");
            assertTrue(value.contains("\"q\\\"uote\""), "the event's JSON escapes a quote");
        }
    }

    @Test
    void minioStoresAndReturnsAnAttachment() {
        try (AttachmentStore att = new AttachmentStore(ENV.get("GOLDEN_S3_ENDPOINT"), ENV.getOrDefault("GOLDEN_S3_BUCKET", "golden-items"),
                ENV.get("GOLDEN_S3_ACCESS_KEY"), ENV.get("GOLDEN_S3_SECRET_KEY"), ENV.getOrDefault("GOLDEN_S3_REGION", "us-east-1"))) {
            att.ensureBucket();
            att.put(7, "attachment-bytes".getBytes(StandardCharsets.UTF_8));
            assertArrayEquals("attachment-bytes".getBytes(StandardCharsets.UTF_8), att.get(7));
        }
    }

    @Test
    void theComposedStoreComesFromEnv() {
        assertInstanceOf(EventingItemStore.class, Backends.fromEnv(ENV));
        assertInstanceOf(InMemoryItemStore.class, Backends.fromEnv(Map.of()));
    }

    /**
     * Replicas open the store at the same moment: CREATE TABLE IF NOT EXISTS alone races (the second creator fails on
     * pg_type's unique index, SQLSTATE 23505), so the migration runs under an advisory lock. Proven on a database of
     * its own, so the race starts from no table at all and no other test is disturbed (B264).
     */
    @Test
    void concurrentOpensMigrateTheTableOnce()
            throws java.sql.SQLException, InterruptedException, java.util.concurrent.ExecutionException {
        String url = ENV.get(DATABASE);
        try (var admin = PostgresItemStore.connect(url); var st = admin.createStatement()) {
            // A constant name (an identifier cannot be a bind parameter): the JVM integration steps run one after
            // another and each runs this test once; a leftover from a killed run is dropped first.
            st.execute("DROP DATABASE IF EXISTS golden_race_jvm WITH (FORCE)");
            st.execute("CREATE DATABASE golden_race_jvm");
            try {
                var uri = java.net.URI.create(url);
                String raceUrl = url.substring(0, url.length() - uri.getRawPath().length()) + "/golden_race_jvm";
                var start = new java.util.concurrent.CyclicBarrier(8);
                try (var pool = java.util.concurrent.Executors.newFixedThreadPool(8)) {
                    var opens = new java.util.ArrayList<java.util.concurrent.Future<?>>();
                    for (int i = 0; i < 8; i++) {
                        opens.add(pool.submit(() -> {
                            var store = new PostgresItemStore(raceUrl);
                            start.await();
                            try {
                                store.open();
                            } finally {
                                store.close();
                            }
                            return null;
                        }));
                    }
                    for (var open : opens) {
                        open.get(); // a failed open rethrows here, failing the test with its cause
                    }
                }
            } finally {
                st.execute("DROP DATABASE golden_race_jvm WITH (FORCE)");
            }
        }
    }
}
