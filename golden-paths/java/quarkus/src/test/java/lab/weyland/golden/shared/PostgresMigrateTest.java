// GENERATED from golden-paths-shared/java/src/test/java/lab/weyland/golden/shared/PostgresMigrateTest.java by scripts/sync-golden-shared.sh: edit the source, not this copy.
package lab.weyland.golden.shared;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.lang.reflect.Proxy;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.SQLException;
import java.sql.Statement;
import java.util.ArrayList;
import java.util.List;
import org.junit.jupiter.api.Test;

/**
 * The DECISIONS PostgresItemStore.migrate makes (B264): take the advisory lock, then create the table, in one
 * transaction; commit on success; roll back and rethrow on failure; always hand the connection back in autocommit.
 * The race itself is proven against a real Postgres (ItemsBackendsIT.concurrentOpensMigrateTheTableOnce); this records
 * the calls a stub connection receives, which is all a stub can honestly verify.
 *
 * <p>SOURCE: golden-paths-shared/java/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
 */
class PostgresMigrateTest {

    /** A connection that records every call; the DDL statement throws when failDdl is set. */
    static Connection recording(List<String> calls, SQLException failDdl) {
        Statement st = (Statement) Proxy.newProxyInstance(Statement.class.getClassLoader(), new Class<?>[] {Statement.class},
                (p, m, a) -> {
                    calls.add("statement." + m.getName());
                    if (m.getName().equals("execute") && failDdl != null) {
                        throw failDdl;
                    }
                    return m.getReturnType() == boolean.class ? Boolean.FALSE : null;
                });
        PreparedStatement lock = (PreparedStatement) Proxy.newProxyInstance(PreparedStatement.class.getClassLoader(),
                new Class<?>[] {PreparedStatement.class}, (p, m, a) -> {
                    calls.add("lock." + m.getName() + (m.getName().equals("setLong") ? "(" + a[1] + ")" : ""));
                    return m.getReturnType() == boolean.class ? Boolean.FALSE : null;
                });
        return (Connection) Proxy.newProxyInstance(Connection.class.getClassLoader(), new Class<?>[] {Connection.class},
                (p, m, a) -> {
                    calls.add(m.getName() + (m.getName().equals("setAutoCommit") ? "(" + a[0] + ")" : ""));
                    return switch (m.getName()) {
                        case "prepareStatement" -> lock;
                        case "createStatement" -> st;
                        default -> null;
                    };
                });
    }

    @Test
    void theLockIsTakenBeforeTheTableAndBothCommitInOneTransaction() throws SQLException {
        List<String> calls = new ArrayList<>();
        PostgresItemStore.migrate(recording(calls, null));
        assertEquals(List.of("setAutoCommit(false)", "prepareStatement", "createStatement",
                "lock.setLong(" + PostgresItemStore.MIGRATION_LOCK + ")", "lock.execute", "statement.execute", "commit",
                "statement.close", "lock.close", "setAutoCommit(true)"), calls);
    }

    @Test
    void aFailedMigrationRollsBackRethrowsAndRestoresAutocommit() {
        List<String> calls = new ArrayList<>();
        SQLException boom = new SQLException("relation \"items\" already exists", "42P07");
        SQLException thrown = assertThrows(SQLException.class, () -> PostgresItemStore.migrate(recording(calls, boom)));
        assertSame(boom, thrown);
        assertEquals(List.of("rollback", "setAutoCommit(true)"), calls.subList(calls.size() - 2, calls.size()));
        assertEquals(-1, calls.indexOf("commit"));
    }
}
