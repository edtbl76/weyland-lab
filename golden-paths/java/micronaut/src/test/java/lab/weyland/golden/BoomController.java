package lab.weyland.golden;

import io.micronaut.context.annotation.Requires;
import io.micronaut.http.annotation.Controller;
import io.micronaut.http.annotation.Get;

/** Test-only: the /boom route (an unhandled exception). Only in the test environment Micronaut sets for @MicronautTest. */
@Controller("/boom")
@Requires(env = "test")
class BoomController {
    @Get
    String boom() {
        throw new IllegalStateException("secret detail");
    }
}
