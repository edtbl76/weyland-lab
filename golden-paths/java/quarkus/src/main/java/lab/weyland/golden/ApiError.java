package lab.weyland.golden;

import java.util.List;
import java.util.Map;

/** C3: an error the envelope carries as-is (status, code, message, and per-field errors for a 422). */
public class ApiError extends RuntimeException {
    private final int status;
    private final String code;
    private final List<Map<String, String>> fields;

    public ApiError(int status, String code, String message) {
        this(status, code, message, null);
    }

    public ApiError(int status, String code, String message, List<Map<String, String>> fields) {
        super(message);
        this.status = status;
        this.code = code;
        this.fields = fields;
    }

    public int status() {
        return status;
    }

    public String code() {
        return code;
    }

    public List<Map<String, String>> fields() {
        return fields;
    }
}
