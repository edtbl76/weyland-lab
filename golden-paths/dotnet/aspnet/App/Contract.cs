// Deep contract v2's framework-neutral half for the .NET golden path (B266): the item store (C7), the error envelope
// (C3), the request id and access-log line (C4), per-route metrics (C5) and the body/query/id rules (C2). Program.cs
// wires them in ASP.NET Core's idiom.
using System.ComponentModel.DataAnnotations;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;
using Prometheus;

namespace Golden;

public sealed record Item(long Id, string Name, string[] Tags);

/// <summary>C7: the store the routes are injected with. Open before the first request; /ready is 503 until then.</summary>
public interface IItemStore
{
    Task OpenAsync(CancellationToken ct = default);
    Task CloseAsync();
    Task<Item> CreateAsync(string name, string[] tags, CancellationToken ct = default);
    Task<Item?> GetAsync(long id, CancellationToken ct = default);
    Task<IReadOnlyList<Item>> ListAsync(int limit, int offset, CancellationToken ct = default);
}

/// <summary>The default store: no backend, so the template runs anywhere.</summary>
public sealed class InMemoryItemStore : IItemStore
{
    private readonly object _gate = new();
    private readonly SortedDictionary<long, Item> _items = new();
    private long _next;

    public bool Closed { get; private set; }

    public Task OpenAsync(CancellationToken ct = default)
    {
        Closed = false;
        return Task.CompletedTask;
    }

    public Task CloseAsync()
    {
        Closed = true;
        return Task.CompletedTask;
    }

    public Task<Item> CreateAsync(string name, string[] tags, CancellationToken ct = default)
    {
        lock (_gate)
        {
            var item = new Item(++_next, name, tags);
            _items[item.Id] = item;
            return Task.FromResult(item);
        }
    }

    public Task<Item?> GetAsync(long id, CancellationToken ct = default)
    {
        lock (_gate)
        {
            return Task.FromResult(_items.TryGetValue(id, out var item) ? item : null);
        }
    }

    public Task<IReadOnlyList<Item>> ListAsync(int limit, int offset, CancellationToken ct = default)
    {
        lock (_gate)
        {
            IReadOnlyList<Item> page = _items.Values.Skip(offset).Take(limit).ToList();
            return Task.FromResult(page);
        }
    }
}

/// <summary>C8: whether /ready answers 200.</summary>
public sealed class Readiness
{
    private volatile bool _ready;
    public bool Ready { get => _ready; set => _ready = value; }
}

/// <summary>Where the service writes its log lines (stdout here, a capture in the tests).</summary>
public sealed class LogSink(Action<string> write)
{
    public void Write(string line) => write(line);
}

/// <summary>C6: validated once at startup (ValidateOnStart), so a bad value stops the service before it serves.</summary>
public sealed class GreetingOptions
{
    public string Greeting { get; set; } = "hello, weyland";
}

public sealed record FieldError(
    [property: JsonPropertyName("field")] string Field,
    [property: JsonPropertyName("message")] string Message);

/// <summary>An error the envelope carries as-is.</summary>
public sealed class ApiError(int status, string code, string message, IReadOnlyList<FieldError>? fields = null) : Exception(message)
{
    public int Status { get; } = status;
    public string Code { get; } = code;
    public IReadOnlyList<FieldError> Fields { get; } = fields ?? [];

    public static ApiError Invalid(params FieldError[] fields) => new(422, "validation_failed", "the request is invalid", fields);
    public static ApiError NotFound(string message) => new(404, "not_found", message);
    public static ApiError NotReady() => new(503, "not_ready", "the service is starting");
    public static ApiError MethodNotAllowed() => new(405, "method_not_allowed", "method not allowed");
    public static ApiError Internal() => new(500, "internal", "internal error");
    public static ApiError MalformedJson() => Invalid(new FieldError("body", "malformed JSON"));
}

public static class Api
{
    public const string RequestIdHeader = "X-Request-ID";
    public const string RequestIdItem = "golden.request_id";

    public static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);

    /// <summary>C3's one error shape: {"error": {code, message, request_id[, fields]}}.</summary>
    public static Dictionary<string, object> Envelope(ApiError e, string requestId)
    {
        var body = new Dictionary<string, object> { ["code"] = e.Code, ["message"] = e.Message, ["request_id"] = requestId };
        if (e.Fields.Count > 0)
        {
            body["fields"] = e.Fields;
        }
        return new Dictionary<string, object> { ["error"] = body };
    }

    /// <summary>The id to use: the one sent, or a new 32-hex one.</summary>
    public static string RequestId(string? sent) =>
        string.IsNullOrEmpty(sent) ? Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(16)) : sent;

    public static string RequestIdOf(HttpContext ctx) => ctx.Items[RequestIdItem] as string ?? "";

    /// <summary>The envelope as a result, for a handler.</summary>
    public static IResult Fail(HttpContext ctx, ApiError e) => Results.Json(Envelope(e, RequestIdOf(ctx)), Json, statusCode: e.Status);

    /// <summary>C4's JSON access-log line, in the order every ecosystem writes it.</summary>
    public static string AccessLine(string method, string path, int status, string requestId, TimeSpan d) =>
        $"{{\"method\":{JsonSerializer.Serialize(method)},\"path\":{JsonSerializer.Serialize(path)},\"status\":{status}," +
        $"\"request_id\":{JsonSerializer.Serialize(requestId)},\"duration_ms\":{d.TotalMilliseconds.ToString(System.Globalization.CultureInfo.InvariantCulture)}}}";

    /// <summary>The log line for an unhandled error (its detail never reaches the client).</summary>
    public static string ErrorLine(string requestId, string error) =>
        JsonSerializer.Serialize(new Dictionary<string, string> { ["event"] = "unhandled_error", ["request_id"] = requestId, ["error"] = error });

    /// <summary>C2's rule for a query parameter: the default when absent, else an int in [lo, hi] or a 422 naming it.</summary>
    public static int IntParam(string name, string? raw, int def, int lo, int hi)
    {
        if (raw is null)
        {
            return def;
        }
        if (!int.TryParse(raw, out var v))
        {
            throw ApiError.Invalid(new FieldError(name, "must be an integer"));
        }
        return v < lo || v > hi ? throw ApiError.Invalid(new FieldError(name, $"must be between {lo} and {hi}")) : v;
    }

    /// <summary>C2's rule for the path id: a positive integer or a 422 naming it.</summary>
    public static long ItemId(string raw) =>
        long.TryParse(raw, out var id) && id >= 1 ? id : throw ApiError.Invalid(new FieldError("id", "must be a positive integer"));

    /// <summary>C2: the body's shape by hand (so a 422 names the field), then its DataAnnotations rules.</summary>
    public static ItemIn ItemIn(JsonElement body)
    {
        if (body.ValueKind != JsonValueKind.Object)
        {
            throw ApiError.Invalid(new FieldError("body", "must be a JSON object"));
        }
        if (!body.TryGetProperty("name", out var name))
        {
            throw ApiError.Invalid(new FieldError("name", "is required"));
        }
        if (name.ValueKind != JsonValueKind.String)
        {
            throw ApiError.Invalid(new FieldError("name", "must be a string"));
        }
        string[] tags = [];
        if (body.TryGetProperty("tags", out var t) && t.ValueKind != JsonValueKind.Null)
        {
            if (t.ValueKind != JsonValueKind.Array || t.EnumerateArray().Any(x => x.ValueKind != JsonValueKind.String))
            {
                throw ApiError.Invalid(new FieldError("tags", "must be a list of strings"));
            }
            tags = t.EnumerateArray().Select(x => x.GetString() ?? "").ToArray();
        }
        var item = new ItemIn { Name = name.GetString() ?? "", Tags = tags };
        var results = new List<ValidationResult>();
        if (!Validator.TryValidateObject(item, new ValidationContext(item), results, validateAllProperties: true))
        {
            throw ApiError.Invalid(results.SelectMany(r => r.MemberNames.Select(m => new FieldError(m.ToLowerInvariant(), r.ErrorMessage ?? "invalid"))).ToArray());
        }
        return item;
    }

    /// <summary>A framework's route in the contract's form: ASP.NET writes /items/{id} already; constraints are dropped.</summary>
    public static string Template(string? route) =>
        route is null ? "" : System.Text.RegularExpressions.Regex.Replace(route, @"\{(\w+)(:[^}]*)?\}", "{$1}");
}

/// <summary>C2's typed body, its rules declared as DataAnnotations: name 1-64 characters, at most 5 tags.</summary>
public sealed class ItemIn
{
    [Required(AllowEmptyStrings = false)]
    [StringLength(64, MinimumLength = 1)]
    public string Name { get; set; } = "";

    [MaxLength(5)]
    public string[] Tags { get; set; } = [];
}

/// <summary>C5 plus the minimal contract's hello counter, on a registry of the app's own (the tests build many apps).</summary>
public sealed class GoldenMetrics
{
    public CollectorRegistry Registry { get; } = Prometheus.Metrics.NewCustomRegistry();
    public Counter Hello { get; }
    private readonly Counter _requests;
    private readonly Histogram _latency;

    public GoldenMetrics()
    {
        var factory = Prometheus.Metrics.WithCustomRegistry(Registry);
        Hello = factory.CreateCounter("golden_hello_requests_total", "Calls to the demo /hello endpoint");
        _requests = factory.CreateCounter("http_requests_total", "HTTP requests by route template and status", "route", "status");
        _latency = factory.CreateHistogram("http_request_duration_seconds", "HTTP request latency by route template", "route");
    }

    /// <summary>One request under its route template ("unmatched" when no route matched).</summary>
    public void Observe(string route, int status, TimeSpan d)
    {
        route = string.IsNullOrEmpty(route) ? "unmatched" : route;
        _requests.WithLabels(route, status.ToString(System.Globalization.CultureInfo.InvariantCulture)).Inc();
        _latency.WithLabels(route).Observe(d.TotalSeconds);
    }
}
