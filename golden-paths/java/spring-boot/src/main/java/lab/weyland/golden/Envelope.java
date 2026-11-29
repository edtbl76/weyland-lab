package lab.weyland.golden;

import jakarta.servlet.http.HttpServletRequest;
import jakarta.validation.ConstraintViolationException;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import com.fasterxml.jackson.databind.JsonMappingException;
import org.springframework.http.ResponseEntity;
import org.springframework.http.converter.HttpMessageNotReadableException;
import org.springframework.web.ErrorResponse;
import org.springframework.web.bind.MethodArgumentNotValidException;
import org.springframework.web.bind.annotation.ExceptionHandler;
import org.springframework.web.bind.annotation.RestControllerAdvice;
import org.springframework.web.method.annotation.HandlerMethodValidationException;
import org.springframework.web.method.annotation.MethodArgumentTypeMismatchException;
import org.springframework.web.servlet.resource.NoResourceFoundException;

/**
 * C3: one envelope {"error": {code, message, request_id}} for every error, from Spring's
 * {@code @RestControllerAdvice}; C2's validation failures become a 422 with per-field errors. An unhandled exception is
 * a 500 whose detail goes to the log, never to the client.
 */
@RestControllerAdvice
public class Envelope {
    private static final String INVALID = "the request is invalid";
    private final AccessLog log;

    Envelope(AccessLog log) {
        this.log = log;
    }

    static ResponseEntity<Map<String, Object>> of(HttpServletRequest req, int status, String code, String message,
                                                  List<Map<String, String>> fields) {
        Map<String, Object> error = new LinkedHashMap<>();
        error.put("code", code);
        error.put("message", message);
        error.put("request_id", String.valueOf(req.getAttribute(RequestIdFilter.REQUEST_ID)));
        if (fields != null) {
            error.put("fields", fields);
        }
        return ResponseEntity.status(status).body(Map.of("error", error));
    }

    private static Map<String, String> field(String name, String message) {
        return Map.of("field", name, "message", message);
    }

    @ExceptionHandler(ApiError.class)
    ResponseEntity<Map<String, Object>> api(ApiError e, HttpServletRequest req) {
        return of(req, e.status(), e.code(), e.getMessage(), e.fields());
    }

    /** A @Valid body that failed its constraints. */
    @ExceptionHandler(MethodArgumentNotValidException.class)
    ResponseEntity<Map<String, Object>> body(MethodArgumentNotValidException e, HttpServletRequest req) {
        List<Map<String, String>> fields = e.getBindingResult().getFieldErrors().stream()
                .map(f -> field(f.getField().replaceAll("\\[.*", ""), String.valueOf(f.getDefaultMessage()))).toList();
        return of(req, 422, "validation_failed", INVALID, fields);
    }

    /** A constrained @RequestParam / @PathVariable (method validation, Spring 6.1+). */
    @ExceptionHandler(HandlerMethodValidationException.class)
    ResponseEntity<Map<String, Object>> params(HandlerMethodValidationException e, HttpServletRequest req) {
        List<Map<String, String>> fields = e.getParameterValidationResults().stream()
                .flatMap(r -> r.getResolvableErrors().stream()
                        .map(err -> field(String.valueOf(r.getMethodParameter().getParameterName()), String.valueOf(err.getDefaultMessage()))))
                .toList();
        return of(req, 422, "validation_failed", INVALID, fields);
    }

    @ExceptionHandler(ConstraintViolationException.class)
    ResponseEntity<Map<String, Object>> constraints(ConstraintViolationException e, HttpServletRequest req) {
        List<Map<String, String>> fields = e.getConstraintViolations().stream()
                .map(v -> field(v.getPropertyPath().toString().replaceAll(".*\\.", ""), v.getMessage())).toList();
        return of(req, 422, "validation_failed", INVALID, fields);
    }

    /** limit=x, /items/abc: a value that does not bind to its type. */
    @ExceptionHandler(MethodArgumentTypeMismatchException.class)
    ResponseEntity<Map<String, Object>> type(MethodArgumentTypeMismatchException e, HttpServletRequest req) {
        return of(req, 422, "validation_failed", INVALID, List.of(field(e.getName(), "must be a " + e.getRequiredType().getSimpleName())));
    }

    /** Malformed JSON, or a JSON type that does not bind (tags: 1 or "not-a-list"): the field, when Jackson knows it. */
    @ExceptionHandler(HttpMessageNotReadableException.class)
    ResponseEntity<Map<String, Object>> unreadable(HttpMessageNotReadableException e, HttpServletRequest req) {
        String name = "body";
        if (e.getCause() instanceof JsonMappingException jme && !jme.getPath().isEmpty()) {
            name = jme.getPath().stream().map(JsonMappingException.Reference::getFieldName)
                    .filter(n -> n != null).findFirst().orElse("body");
        }
        return of(req, 422, "validation_failed", INVALID, List.of(field(name, "malformed or mistyped JSON")));
    }

    @ExceptionHandler(NoResourceFoundException.class)
    ResponseEntity<Map<String, Object>> noRoute(NoResourceFoundException e, HttpServletRequest req) {
        return of(req, 404, "not_found", "no route for " + req.getMethod() + " " + req.getRequestURI(), null);
    }

    @ExceptionHandler(Exception.class)
    ResponseEntity<Map<String, Object>> unhandled(Exception e, HttpServletRequest req) {
        // Spring's own client errors (405, 415, ...) implement ErrorResponse: they keep their status in the envelope
        if (e instanceof ErrorResponse er && er.getStatusCode().is4xxClientError()) {
            int status = er.getStatusCode().value();
            String code = switch (status) {
                case 404 -> "not_found";                         // an unknown route: NoHandlerFoundException
                case 405 -> "method_not_allowed";
                default -> "http_error";
            };
            return of(req, status, code, status == 404 ? "no route for " + req.getMethod() + " " + req.getRequestURI() : e.getMessage(), null);
        }
        log.line("{\"event\":\"unhandled_error\",\"request_id\":\"" + req.getAttribute(RequestIdFilter.REQUEST_ID)
                + "\",\"error\":" + lab.weyland.golden.shared.Json.string(String.valueOf(e)) + "}");
        return of(req, 500, "internal", "internal error", null);
    }
}
