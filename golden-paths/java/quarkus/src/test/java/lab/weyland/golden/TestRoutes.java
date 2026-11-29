package lab.weyland.golden;

import io.quarkus.test.Mock;
import jakarta.enterprise.context.ApplicationScoped;
import jakarta.enterprise.inject.Produces;
import jakarta.inject.Singleton;
import jakarta.ws.rs.GET;
import jakarta.ws.rs.Path;

/** Test-only: the /boom route (an unhandled exception) and a capturing access log (production writes to stdout). */
@Path("/boom")
public class TestRoutes {
    @GET
    public String boom() {
        throw new IllegalStateException("secret detail");
    }

    @ApplicationScoped
    static class Logs {
        @Produces
        @Singleton
        @Mock
        AccessLog capturing() {
            return AccessLog.capturing();
        }
    }
}
