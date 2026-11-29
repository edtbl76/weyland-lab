package lab.weyland.golden;

import io.micronaut.core.convert.exceptions.ConversionErrorException;
import io.micronaut.http.HttpRequest;
import io.micronaut.http.HttpResponse;
import io.micronaut.http.HttpStatus;
import io.micronaut.http.annotation.Controller;
import io.micronaut.http.annotation.Error;
import io.micronaut.http.codec.CodecException;
import io.micronaut.json.JsonSyntaxException;
import io.micronaut.web.router.exceptions.UnsatisfiedRouteException;
import io.swagger.v3.oas.annotations.Hidden;
import jakarta.validation.ConstraintViolationException;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import lab.weyland.golden.shared.Json;

/**
 * C3: one envelope {"error": {code, message, request_id}} for every error, from Micronaut's global {@code @Error}
 * handlers; C2's validation and binding failures become a 422 with per-field errors. An unhandled exception is a 500
 * whose detail goes to the log, never to the client.
 */
@Hidden
@Controller
public class ErrorHandlers {
    private static final String INVALID = "the request is invalid";
    // Micronaut serde names the property it could not decode: "Error decoding property [List tags] of type ..."
    private static final Pattern DECODED_PROPERTY = Pattern.compile("property \\[[^\\]]*?(\\w+)\\]");

    private final AccessLog log;

    ErrorHandlers(AccessLog log) {
        this.log = log;
    }

    static HttpResponse<Map<String, Object>> of(HttpRequest<?> req, int status, String code, String message,
                                                 List<Map<String, String>> fields) {
        Map<String, Object> error = new LinkedHashMap<>();
        error.put("code", code);
        error.put("message", message);
        error.put("request_id", RequestIdFilter.requestId(req));
        if (fields != null) {
            error.put("fields", fields);
        }
        return HttpResponse.<Map<String, Object>>status(HttpStatus.valueOf(status)).body(Map.of("error", error));
    }

    private static Map<String, String> field(String name, String message) {
        return Map.of("field", name, "message", message);
    }

    @Error(global = true)
    HttpResponse<Map<String, Object>> api(HttpRequest<?> req, ApiError e) {
        return of(req, e.status(), e.code(), e.getMessage(), e.fields());
    }

    /** A @Valid body or a constrained parameter: the last named node of the property path is the field. */
    @Error(global = true)
    HttpResponse<Map<String, Object>> invalid(HttpRequest<?> req, ConstraintViolationException e) {
        List<Map<String, String>> fields = e.getConstraintViolations().stream().map(v -> {
            String name = null;
            for (var node : v.getPropertyPath()) {
                if (node.getName() != null && !node.getName().startsWith("<")) {
                    name = node.getName();
                }
            }
            return field(name == null ? "body" : name, v.getMessage());
        }).distinct().toList();
        return of(req, 422, "validation_failed", INVALID, fields);
    }

    /** limit=x, /items/abc: a value that does not convert to its parameter's type. */
    @Error(global = true)
    HttpResponse<Map<String, Object>> conversion(HttpRequest<?> req, ConversionErrorException e) {
        String name = decodedProperty(e);                         // a body property (tags: "not-a-list"), when named
        return of(req, 422, "validation_failed", INVALID, List.of(name != null ? field(name, "malformed or mistyped JSON")
                : field(e.getArgument().getName(), "must be a " + e.getArgument().getType().getSimpleName())));
    }

    /** The body property serde could not decode, from the cause chain's messages; null when none names one. */
    static String decodedProperty(Throwable e) {
        for (Throwable t = e; t != null; t = t.getCause()) {
            Matcher m = DECODED_PROPERTY.matcher(String.valueOf(t.getMessage()));
            if (m.find()) {
                return m.group(1);
            }
        }
        return null;
    }

    @Error(global = true)
    HttpResponse<Map<String, Object>> unsatisfied(HttpRequest<?> req, UnsatisfiedRouteException e) {
        return of(req, 422, "validation_failed", INVALID, List.of(field(e.getArgument().getName(), "is required")));
    }

    /** Malformed JSON, or a JSON type that does not bind (tags: 1, tags: "not-a-list"): the field, when serde names it. */
    @Error(global = true)
    HttpResponse<Map<String, Object>> unreadable(HttpRequest<?> req, CodecException e) {
        String name = decodedProperty(e);
        return of(req, 422, "validation_failed", INVALID, List.of(field(name == null ? "body" : name, "malformed or mistyped JSON")));
    }

    /** A body that is not JSON at all. */
    @Error(global = true)
    HttpResponse<Map<String, Object>> malformed(HttpRequest<?> req, JsonSyntaxException e) {
        return of(req, 422, "validation_failed", INVALID, List.of(field("body", "malformed JSON")));
    }

    @Error(status = HttpStatus.NOT_FOUND, global = true)
    HttpResponse<Map<String, Object>> notFound(HttpRequest<?> req) {
        return of(req, 404, "not_found", "no route for " + req.getMethodName() + " " + req.getPath(), null);
    }

    @Error(status = HttpStatus.METHOD_NOT_ALLOWED, global = true)
    HttpResponse<Map<String, Object>> notAllowed(HttpRequest<?> req) {
        return of(req, 405, "method_not_allowed", req.getMethodName() + " is not allowed on " + req.getPath(), null);
    }

    @Error(global = true)
    HttpResponse<Map<String, Object>> unhandled(HttpRequest<?> req, Throwable e) {
        log.line("{\"event\":\"unhandled_error\",\"request_id\":" + Json.string(RequestIdFilter.requestId(req))
                + ",\"error\":" + Json.string(String.valueOf(e)) + "}");
        return of(req, 500, "internal", "internal error", null);
    }
}
