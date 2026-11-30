// GENERATED from golden-paths-shared/java/src/main/java/lab/weyland/golden/shared/PostgresItemStore.java by scripts/sync-golden-shared.sh: edit the source, not this copy.
package lab.weyland.golden.shared;

import java.sql.Array;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Optional;
import java.util.Properties;

/**
 * The ItemStore on Postgres (pgjdbc, B263). One connection, serialised: a template, not a pool tuning guide. The
 * driver is a {@code provided} dependency: on the test classpath, never in an image unless a service adds it.
 *
 * <p>SOURCE: golden-paths-shared/java/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
 */
public final class PostgresItemStore implements ItemStore {
    static final String TABLE = """
            CREATE TABLE IF NOT EXISTS items (
                id   BIGSERIAL PRIMARY KEY,
                name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 64),
                tags TEXT[] NOT NULL DEFAULT '{}'
            )""";

    private final String url;
    private Connection conn;

    /** {@code url}: a JDBC URL, or a {@code postgresql://user:pass@host:port/db} URL (as the other ecosystems take). */
    public PostgresItemStore(String url) {
        this.url = url;
    }

    @Override
    public synchronized void open() {
        try {
            conn = connect(url);
            migrate(conn);
        } catch (SQLException e) {
            throw new IllegalStateException("postgres: cannot open " + redact(url) + ": " + e.getMessage(), e);
        }
    }

    @Override
    public synchronized void close() {
        try {
            if (conn != null) {
                conn.close();
            }
        } catch (SQLException e) {
            throw new IllegalStateException("postgres: close failed: " + e.getMessage(), e);
        }
    }

    @Override
    public synchronized Item create(String name, List<String> tags) {
        try (PreparedStatement ps = conn.prepareStatement(
                "INSERT INTO items (name, tags) VALUES (?, ?) RETURNING id, name, tags")) {
            ps.setString(1, name);
            ps.setArray(2, conn.createArrayOf("text", tags.toArray()));
            try (ResultSet rs = ps.executeQuery()) {
                rs.next();
                return row(rs);
            }
        } catch (SQLException e) {
            throw new IllegalStateException("postgres: insert failed: " + e.getMessage(), e);
        }
    }

    @Override
    public synchronized Optional<Item> get(long id) {
        try (PreparedStatement ps = conn.prepareStatement("SELECT id, name, tags FROM items WHERE id = ?")) {
            ps.setLong(1, id);
            try (ResultSet rs = ps.executeQuery()) {
                return rs.next() ? Optional.of(row(rs)) : Optional.empty();
            }
        } catch (SQLException e) {
            throw new IllegalStateException("postgres: select failed: " + e.getMessage(), e);
        }
    }

    @Override
    public synchronized List<Item> list(int limit, int offset) {
        try (PreparedStatement ps = conn.prepareStatement(
                "SELECT id, name, tags FROM items ORDER BY id LIMIT ? OFFSET ?")) {
            ps.setInt(1, limit);
            ps.setInt(2, offset);
            List<Item> out = new ArrayList<>();
            try (ResultSet rs = ps.executeQuery()) {
                while (rs.next()) {
                    out.add(row(rs));
                }
            }
            return out;
        } catch (SQLException e) {
            throw new IllegalStateException("postgres: list failed: " + e.getMessage(), e);
        }
    }

    private static Item row(ResultSet rs) throws SQLException {
        Array tags = rs.getArray("tags");
        return new Item(rs.getLong("id"), rs.getString("name"), Arrays.asList((String[]) tags.getArray()));
    }

    /** The advisory-lock key the items migration holds; the same constant in every ecosystem's store ("golden"). */
    static final long MIGRATION_LOCK = 0x676F6C64656EL;

    /**
     * Replicas open at the same moment, and CREATE TABLE IF NOT EXISTS alone races (the second creator fails with
     * 23505 or 42P07): migrate in a transaction under an advisory lock, released at commit (B264).
     */
    static void migrate(Connection conn) throws SQLException {
        conn.setAutoCommit(false);
        try (var lock = conn.prepareStatement("SELECT pg_advisory_xact_lock(?)"); var st = conn.createStatement()) {
            lock.setLong(1, MIGRATION_LOCK);
            lock.execute();
            st.execute(TABLE);
            conn.commit();
        } catch (SQLException e) {
            conn.rollback();
            throw e;
        } finally {
            conn.setAutoCommit(true);
        }
    }

    /**
     * A JDBC connection from a JDBC URL or a libpq-style postgresql:// URL (credentials split out of the URL). Through
     * org.postgresql.Driver directly, not DriverManager: DriverManager only returns drivers visible to the caller's
     * classloader, so in a JVM where a framework loaded the driver first (Quarkus's test classloader, B263) the lookup
     * fails with "No suitable driver" depending on test order.
     */
    static Connection connect(String url) throws SQLException {
        String jdbc = url;
        Properties props = new Properties();
        if (!url.startsWith("jdbc:")) {
            var uri = java.net.URI.create(url);
            String[] userInfo = uri.getUserInfo() == null ? new String[0] : uri.getUserInfo().split(":", 2);
            jdbc = "jdbc:postgresql://" + uri.getHost() + ":" + (uri.getPort() > 0 ? uri.getPort() : 5432) + uri.getPath();
            if (userInfo.length > 0) {
                props.setProperty("user", userInfo[0]);
            }
            if (userInfo.length > 1) {
                props.setProperty("password", userInfo[1]);
            }
        }
        Connection conn = new org.postgresql.Driver().connect(jdbc, props);
        if (conn == null) {
            throw new SQLException("not a PostgreSQL JDBC URL: " + redact(jdbc));
        }
        return conn;
    }

    /** The URL without its password, for an error message. */
    static String redact(String url) {
        return url.replaceAll("://([^:/@]+):[^@]*@", "://$1:***@");
    }
}
