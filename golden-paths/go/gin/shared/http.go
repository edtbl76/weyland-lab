// GENERATED from golden-paths-shared/go/shared/http.go by scripts/sync-golden-shared.sh: edit the source, not this copy.
// The HTTP-side helpers every Go path uses whatever its framework: the error envelope (C3), the request id and the
// JSON access-log line (C4), the per-route metrics (C5), and the query-parameter rules (C2).
//
// SOURCE: golden-paths-shared/go/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
package shared

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/prometheus/client_golang/prometheus"
)

// FieldError names one invalid input.
type FieldError struct {
	Field   string `json:"field"`
	Message string `json:"message"`
}

// APIError is an error the envelope carries as-is.
type APIError struct {
	Status  int
	Code    string
	Message string
	Fields  []FieldError
}

func (e *APIError) Error() string { return e.Message }

// Invalid is C2's 422 naming the fields.
func Invalid(fields ...FieldError) *APIError {
	return &APIError{Status: 422, Code: "validation_failed", Message: "the request is invalid", Fields: fields}
}

// NotFound is the 404 for an unknown id or route.
func NotFound(message string) *APIError {
	return &APIError{Status: 404, Code: "not_found", Message: message}
}

// NotReady is /ready's 503 before the store is open.
func NotReady() *APIError {
	return &APIError{Status: 503, Code: "not_ready", Message: "the service is starting"}
}

// Internal is the 500 for an unhandled error: the detail goes to the log, never to the client.
func Internal() *APIError { return &APIError{Status: 500, Code: "internal", Message: "internal error"} }

type envelopeBody struct {
	Code      string       `json:"code"`
	Message   string       `json:"message"`
	RequestID string       `json:"request_id"`
	Fields    []FieldError `json:"fields,omitempty"`
}

// Envelope is C3's one error shape: {"error": {code, message, request_id[, fields]}}.
func Envelope(e *APIError, requestID string) map[string]any {
	return map[string]any{"error": envelopeBody{Code: e.Code, Message: e.Message, RequestID: requestID, Fields: e.Fields}}
}

// RequestIDHeader is C4's header, echoed when sent and generated when absent.
const RequestIDHeader = "X-Request-ID"

// RequestID is the id to use: the one sent, or a new 32-hex one.
func RequestID(sent string) string {
	if sent != "" {
		return sent
	}
	b := make([]byte, 16)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

// AccessLine is C4's JSON access-log line.
func AccessLine(method, path string, status int, requestID string, d time.Duration) string {
	m, _ := json.Marshal(method)
	p, _ := json.Marshal(path)
	r, _ := json.Marshal(requestID)
	return fmt.Sprintf(`{"method":%s,"path":%s,"status":%d,"request_id":%s,"duration_ms":%v}`, m, p, status, r,
		float64(d.Microseconds())/1000)
}

// ErrorLine is the log line for an unhandled error (its detail never reaches the client).
func ErrorLine(requestID string, err error) string {
	r, _ := json.Marshal(requestID)
	e, _ := json.Marshal(fmt.Sprint(err))
	return fmt.Sprintf(`{"event":"unhandled_error","request_id":%s,"error":%s}`, r, e)
}

// Metrics is C5 plus the minimal contract's hello counter, on a registry of the app's own (tests build many apps;
// the default registry is global).
type Metrics struct {
	Registry *prometheus.Registry
	Hello    prometheus.Counter
	requests *prometheus.CounterVec
	latency  *prometheus.HistogramVec
}

func NewMetrics() *Metrics {
	m := &Metrics{
		Registry: prometheus.NewRegistry(),
		Hello:    prometheus.NewCounter(prometheus.CounterOpts{Name: "golden_hello_requests_total", Help: "Calls to the demo /hello endpoint"}),
		requests: prometheus.NewCounterVec(prometheus.CounterOpts{Name: "http_requests_total", Help: "HTTP requests by route template and status"},
			[]string{"route", "status"}),
		latency: prometheus.NewHistogramVec(prometheus.HistogramOpts{Name: "http_request_duration_seconds", Help: "HTTP request latency by route template"},
			[]string{"route"}),
	}
	m.Registry.MustRegister(m.Hello, m.requests, m.latency)
	return m
}

// Observe records one request under its route template ("unmatched" when no route matched).
func (m *Metrics) Observe(route string, status int, d time.Duration) {
	if route == "" {
		route = "unmatched"
	}
	m.requests.WithLabelValues(route, strconv.Itoa(status)).Inc()
	m.latency.WithLabelValues(route).Observe(d.Seconds())
}

// IntParam is C2's rule for a query parameter: default when absent, else an int in [lo, hi] or a 422 naming it.
func IntParam(name, raw string, present bool, def, lo, hi int) (int, *APIError) {
	if !present {
		return def, nil
	}
	v, err := strconv.Atoi(raw)
	if err != nil {
		return 0, Invalid(FieldError{name, "must be an integer"})
	}
	if v < lo || v > hi {
		return 0, Invalid(FieldError{name, fmt.Sprintf("must be between %d and %d", lo, hi)})
	}
	return v, nil
}

// ItemID is C2's rule for the path id: a positive integer or a 422 naming it.
func ItemID(raw string) (int64, *APIError) {
	id, err := strconv.ParseInt(raw, 10, 64)
	if err != nil || id < 1 {
		return 0, Invalid(FieldError{"id", "must be a positive integer"})
	}
	return id, nil
}

// ItemRules are C2's body rules once a framework has bound the JSON: name 1-64 characters, at most 5 tags.
func ItemRules(name string, tags []string) *APIError {
	if n := len([]rune(name)); n < 1 || n > 64 {
		return Invalid(FieldError{"name", "length must be 1 to 64"})
	}
	if len(tags) > 5 {
		return Invalid(FieldError{"tags", "at most 5"})
	}
	return nil
}

// Page is GET /items' answer.
func Page(items []Item, limit, offset int) map[string]any {
	if items == nil {
		items = []Item{}
	}
	return map[string]any{"items": items, "limit": limit, "offset": offset}
}

var colonParam = regexp.MustCompile(`:([A-Za-z_][A-Za-z0-9_]*)`)

// Template is a framework's route in the contract's form: Gin, Echo and Fiber write /items/:id, C5 labels /items/{id}.
func Template(route string) string { return colonParam.ReplaceAllString(route, "{$1}") }

// JSONError is C2's 422 for a body encoding/json could not decode: the field when it names one, else the body.
func JSONError(err error) *APIError {
	var te *json.UnmarshalTypeError
	if errors.As(err, &te) && te.Field != "" {
		return Invalid(FieldError{strings.Split(te.Field, ".")[0], "must be a " + te.Type.String()})
	}
	return Invalid(FieldError{"body", "malformed JSON"})
}

// DecodeItem is C2 by hand, for the stdlib path (net/http has no validation library by design): decode the body,
// require the name, then apply ItemRules.
func DecodeItem(body io.Reader) (string, []string, *APIError) {
	var in struct {
		Name *string  `json:"name"`
		Tags []string `json:"tags"`
	}
	if err := json.NewDecoder(body).Decode(&in); err != nil {
		return "", nil, JSONError(err)
	}
	if in.Name == nil {
		return "", nil, Invalid(FieldError{"name", "is required"})
	}
	if in.Tags == nil {
		in.Tags = []string{}
	}
	if bad := ItemRules(*in.Name, in.Tags); bad != nil {
		return "", nil, bad
	}
	return *in.Name, in.Tags, nil
}
