package lab.weyland.golden;

import io.micronaut.core.io.ResourceResolver;
import io.micronaut.http.HttpResponse;
import io.micronaut.http.MediaType;
import io.micronaut.http.annotation.Controller;
import io.micronaut.http.annotation.Get;
import io.micronaut.http.annotation.Produces;
import io.swagger.v3.oas.annotations.Hidden;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;

/**
 * C10: the OpenAPI document micronaut-openapi generated at COMPILE time (openapi.properties), served at /openapi.json.
 * A missing document is a 500, never an empty 200: a build that skipped the processor must not look described.
 */
@Hidden
@Controller("/openapi.json")
public class OpenApiController {
    private final ResourceResolver resources;

    OpenApiController(ResourceResolver resources) {
        this.resources = resources;
    }

    @Get
    @Produces(MediaType.APPLICATION_JSON)
    HttpResponse<String> document() throws IOException {
        InputStream in = resources.getResourceAsStream("classpath:META-INF/swagger/openapi.json")
                .orElseThrow(() -> new IllegalStateException("META-INF/swagger/openapi.json was not generated"));
        try (in) {
            return HttpResponse.ok(new String(in.readAllBytes(), StandardCharsets.UTF_8));
        }
    }
}
