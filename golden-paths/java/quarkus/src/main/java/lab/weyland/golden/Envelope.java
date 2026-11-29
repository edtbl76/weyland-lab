package lab.weyland.golden;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.JsonMappingException;
import com.fasterxml.jackson.databind.exc.MismatchedInputException;
import jakarta.validation.ConstraintViolationException;
import jakarta.ws.rs.WebApplicationException;
import jakarta.ws.rs.container.ContainerRequestContext;
import jakarta.ws.rs.core.MediaType;
import jakarta.ws.rs.core.Response;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import lab.weyland.golden.shared.Json;
import org.jboss.resteasy.reactive.server.ServerExceptionMapper;

/**
 * C3: one envelope {"error": {code, message, request_id}} for every error, from Quarkus REST's
 * {@code @ServerExceptionMapper}s; C2's validation failures become a 422 with per-field errors. An unhandled exception
 * is a 500 whose detail goes to the log, never to the client.
 */
public class Envelope {
    private static final String INVALID = "the request is invalid";
    private final AccessLog log;

    Envelope(AccessLog log) {
        this.log = log;
    }

    static Response of(ContainerRequestContext req, int status, String code, String message, List<Map<String, String>> fields) {
        Map<String, Object> error = new LinkedHashMap<>();
        error.put("code", code);
        error.put("message", message);
        error.put("request_id", String.valueOf(req.getProperty(RequestContext.REQUEST_ID)));
        if (fields != null) {
            error.put("fields", fields);
        }
        return Response.status(status).type(MediaType.APPLICATION_JSON).entity(Map.of("error", error)).build();
    }

    private static Map<String, String> field(String name, String message) {
        return Map.of("field", name, "message", message);
    }

    @ServerExceptionMapper
    public Response api(ApiError e, ContainerRequestContext req) {
        return of(req, e.status(), e.code(), e.getMessage(), e.fields());
    }

    /** The body record or a parameter failed its constraints: the leaf of the property path names the field. */
    @ServerExceptionMapper
    public Response invalid(ConstraintViolationException e, ContainerRequestContext req) {
        List<Map<String, String>> fields = e.getConstraintViolations().stream().map(v -> {
            String name = null;
            for (var node : v.getPropertyPath()) {
                if (node.getName() != null && !node.getName().startsWith("<")) {
                    name = node.getName();                  // the last named node: "tags" for tags[0], "limit" for a param
                }
            }
            return field(name == null ? "body" : name, v.getMessage());
        }).distinct().toList();
        return of(req, 422, "validation_failed", INVALID, fields);
    }

    /** Malformed JSON, or a JSON type that does not bind (tags: 1, tags: "not-a-list"): the field, when Jackson knows it. */
    @ServerExceptionMapper
    public Response unreadable(JsonProcessingException e, ContainerRequestContext req) {
        String name = "body";
        if (e instanceof JsonMappingException jme) {
            name = jme.getPath().stream().map(JsonMappingException.Reference::getFieldName)
                    .filter(n -> n != null).findFirst().orElse("body");
        }
        return of(req, 422, "validation_failed", INVALID, List.of(field(name, "malformed or mistyped JSON")));
    }

    /** A JSON type that does not bind (tags: 1, tags: "not-a-list"). Quarkus REST ships a built-in mapper for exactly
     *  this type, which outranks the JsonProcessingException mapper above; an application mapper of the same type wins. */
    @ServerExceptionMapper
    public Response mistyped(MismatchedInputException e, ContainerRequestContext req) {
        return unreadable(e, req);
    }

    /** JAX-RS's own errors (404 for an unknown route, 405, 415) keep their status in the envelope. */
    @ServerExceptionMapper
    public Response web(WebApplicationException e, ContainerRequestContext req) {
        if (e.getCause() instanceof JsonProcessingException json) {
            return unreadable(json, req);                       // Quarkus REST wraps a body it cannot read in a 400
        }
        int status = e.getResponse().getStatus();
        if (status >= 500) {
            return unhandled(e, req);
        }
        String code = switch (status) {
            case 404 -> "not_found";
            case 405 -> "method_not_allowed";
            default -> "http_error";
        };
        String message = status == 404 ? "no route for " + req.getMethod() + " " + req.getUriInfo().getPath() : e.getMessage();
        return of(req, status, code, message, null);
    }

    @ServerExceptionMapper
    public Response unhandled(Throwable e, ContainerRequestContext req) {
        log.line("{\"event\":\"unhandled_error\",\"request_id\":" + Json.string(String.valueOf(req.getProperty(RequestContext.REQUEST_ID)))
                + ",\"error\":" + Json.string(String.valueOf(e)) + "}");
        return of(req, 500, "internal", "internal error", null);
    }
}
