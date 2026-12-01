// Golden path — C#/.NET 10 / ASP.NET Core minimal API (B160; deep contract v2, B266). Runnable, ephemeral, extendable.
//
// The minimal contract (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
// (docs/concepts/golden-path-capabilities.md), each row in ASP.NET Core's idiom (the neutral half is Contract.cs):
//
//   C1 routing      minimal API: GET /items?limit&offset, GET /items/{id}, POST /items
//   C2 validation   DataAnnotations on ItemIn (System.ComponentModel.DataAnnotations.Validator); a bad body,
//                   query, id or JSON is a 422 naming the field
//   C3 errors       one middleware: an ApiError or any unhandled exception becomes the envelope (the detail goes to
//                   the log); endpoint routing's 404 / 405 get it too
//   C4 middleware   app.Use: X-Request-ID + one JSON access-log line per request
//   C5 metrics      http_requests_total{route,status} + http_request_duration_seconds, by the RouteEndpoint pattern
//   C6 config       options validated on start (ValidateOnStart): an empty GOLDEN_GREETING stops startup
//   C7 DI           the built-in container: IItemStore, options, metrics and the log sink are injected
//   C8 lifecycle    StoreLifecycle (IHostedLifecycleService): the store opens once the server listens, /ready flips;
//                   SIGTERM drains (HostOptions.ShutdownTimeout), then the store closes
//   C9 tests        WebApplicationFactory<Program>, one test per row (../tests)
//   C10 OpenAPI     native: Microsoft.AspNetCore.OpenApi, GET /openapi/v1.json
//   C11 tracing     OpenTelemetry ASP.NET Core instrumentation over OTLP/HTTP, when OTEL_EXPORTER_OTLP_ENDPOINT is set
//
// Scaffold FROM it: scripts/new-service.sh dotnet/aspnet <your-service>.
using System.Diagnostics;
using System.Text.Json;
using Golden;
using Microsoft.AspNetCore.Routing;
using Microsoft.Extensions.Options;
using OpenTelemetry.Exporter;
using OpenTelemetry.Resources;
using OpenTelemetry.Trace;

var builder = WebApplication.CreateBuilder(args);

// C6: validated on start, so a bad value stops the service before it serves
builder.Services.AddOptions<GreetingOptions>()
    .Configure<IConfiguration>((o, c) =>
    {
        if (c["GOLDEN_GREETING"] is { } greeting)
        {
            o.Greeting = greeting;
        }
    })
    .Validate(o => !string.IsNullOrWhiteSpace(o.Greeting), "GOLDEN_GREETING must not be empty")
    .ValidateOnStart();

// C7: the store (in-memory unless a backend is configured: then this build refuses), the readiness, metrics and log
builder.Services.AddSingleton<IItemStore>(sp => Stores.Default(sp.GetRequiredService<IConfiguration>()));
builder.Services.AddSingleton<Readiness>();
builder.Services.AddSingleton<GoldenMetrics>();
builder.Services.AddSingleton(new LogSink(Console.WriteLine));
builder.Services.AddSingleton<TestGate>();
builder.Services.AddHostedService<StoreLifecycle>();
builder.Services.Configure<HostOptions>(o => o.ShutdownTimeout = TimeSpan.FromSeconds(20)); // C8: the drain's grace

builder.Services.AddOpenApi(); // C10

// C11: traced only when an OTLP endpoint is configured
if (builder.Configuration["OTEL_EXPORTER_OTLP_ENDPOINT"] is { Length: > 0 } endpoint)
{
    builder.Services.AddOpenTelemetry()
        .ConfigureResource(r => r.AddService(Service.Name))
        .WithTracing(t => t
            .AddAspNetCoreInstrumentation()
            .AddOtlpExporter(o =>
            {
                o.Endpoint = new Uri(endpoint.TrimEnd('/') + "/v1/traces");
                o.Protocol = OtlpExportProtocol.HttpProtobuf;
            }));
}

var app = builder.Build();

// C3 + C4 + C5: the request id first, so every response and log line carries it
app.Use(async (ctx, next) =>
{
    var clock = Stopwatch.StartNew();
    var log = ctx.RequestServices.GetRequiredService<LogSink>();
    var rid = Api.RequestId(ctx.Request.Headers[Api.RequestIdHeader].FirstOrDefault());
    ctx.Items[Api.RequestIdItem] = rid;
    ctx.Response.Headers[Api.RequestIdHeader] = rid;
    try
    {
        await next(ctx);
        if (!ctx.Response.HasStarted && ctx.Response.StatusCode is 404 or 405)
        {
            var e = ctx.Response.StatusCode == 405
                ? ApiError.MethodNotAllowed()
                : ApiError.NotFound($"no route for {ctx.Request.Method} {ctx.Request.Path}");
            await WriteEnvelope(ctx, e);
        }
    }
    catch (ApiError e) when (!ctx.Response.HasStarted)
    {
        await WriteEnvelope(ctx, e);
    }
    catch (Exception e) when (!ctx.Response.HasStarted)
    {
        log.Write(Api.ErrorLine(rid, e.Message)); // the detail goes to the log, never to the client
        await WriteEnvelope(ctx, ApiError.Internal());
    }
    var route = Api.Template((ctx.GetEndpoint() as RouteEndpoint)?.RoutePattern.RawText);
    ctx.RequestServices.GetRequiredService<GoldenMetrics>().Observe(route, ctx.Response.StatusCode, clock.Elapsed);
    log.Write(Api.AccessLine(ctx.Request.Method, ctx.Request.Path.Value ?? "", ctx.Response.StatusCode, rid, clock.Elapsed));
});

app.MapOpenApi(); // C10: GET /openapi/v1.json

app.MapGet("/health", () => Results.Json(new { status = "ok" }));
app.MapGet("/ready", (Readiness r, HttpContext ctx) =>
    r.Ready ? Results.Json(new { status = "ready" }) : Api.Fail(ctx, ApiError.NotReady()));
app.MapGet("/hello", (IOptions<GreetingOptions> greeting, GoldenMetrics metrics) =>
{
    metrics.Hello.Inc();
    return Results.Json(new { service = Service.Name, message = greeting.Value.Greeting });
});
app.MapGet("/metrics", async (GoldenMetrics metrics, HttpContext ctx) =>
{
    ctx.Response.ContentType = "text/plain; version=0.0.4";
    await metrics.Registry.CollectAndExportAsTextAsync(ctx.Response.Body, ctx.RequestAborted);
}).ExcludeFromDescription();

app.MapGet("/items", async (string? limit, string? offset, IItemStore store, CancellationToken ct) =>
{
    var l = Api.IntParam("limit", limit, 20, 1, 100);
    var o = Api.IntParam("offset", offset, 0, 0, int.MaxValue);
    return Results.Json(new { items = await store.ListAsync(l, o, ct), limit = l, offset = o });
});
app.MapGet("/items/{id}", async (string id, IItemStore store, HttpContext ctx, CancellationToken ct) =>
{
    var itemId = Api.ItemId(id);
    return await store.GetAsync(itemId, ct) is { } item
        ? Results.Json(item)
        : Api.Fail(ctx, ApiError.NotFound($"item {itemId} not found"));
});
app.MapPost("/items", async (HttpRequest request, IItemStore store, CancellationToken ct) =>
{
    JsonElement body;
    try
    {
        body = await request.ReadFromJsonAsync<JsonElement>(ct);
    }
    catch (JsonException)
    {
        throw ApiError.MalformedJson();
    }
    var item = Api.ItemIn(body);
    return Results.Json(await store.CreateAsync(item.Name, item.Tags, ct), statusCode: 201);
});

if (app.Configuration["GOLDEN_TEST_ROUTES"] == "1") // the tests' routes: an unhandled error and an in-flight request
{
    app.MapGet("/boom", string () => throw new InvalidOperationException("secret detail"));
    app.MapGet("/slow", async (TestGate gate) =>
    {
        gate.Entered.TrySetResult();
        await gate.Release.Task;
        return Results.Json(new { done = true });
    });
}

app.Run();

static Task WriteEnvelope(HttpContext ctx, ApiError e)
{
    ctx.Response.Clear();
    ctx.Response.Headers[Api.RequestIdHeader] = Api.RequestIdOf(ctx);
    ctx.Response.StatusCode = e.Status;
    return ctx.Response.WriteAsJsonAsync(Api.Envelope(e, Api.RequestIdOf(ctx)), Api.Json);
}

/// <summary>The one place a scaffolded service is renamed (scripts/new-service.sh rewrites this token).</summary>
public static class Service
{
    public const string Name = "golden-dotnet-aspnet";
}

/// <summary>C8: the store opens once the server listens (/ready is 503 until then) and closes after the drain.</summary>
public sealed class StoreLifecycle(IItemStore store, Readiness readiness) : IHostedLifecycleService
{
    public Task StartingAsync(CancellationToken ct) => Task.CompletedTask;
    public Task StartAsync(CancellationToken ct) => Task.CompletedTask;

    public async Task StartedAsync(CancellationToken ct)
    {
        await store.OpenAsync(ct); // a store that cannot open fails startup
        readiness.Ready = true;
    }

    public Task StoppingAsync(CancellationToken ct)
    {
        readiness.Ready = false; // stop being ready, then drain
        return Task.CompletedTask;
    }

    public Task StopAsync(CancellationToken ct) => Task.CompletedTask;
    public Task StoppedAsync(CancellationToken ct) => store.CloseAsync(); // after the server drained
}

/// <summary>The drain test's in-flight request: /slow signals it entered, then waits to be released.</summary>
public sealed class TestGate
{
    public TaskCompletionSource Entered { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
    public TaskCompletionSource Release { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
}

/// <summary>The store this build can make: in-memory. A backend is refused here (fail closed, never a silent fallback):
/// the clients live in ../Backends, which a service that uses one references and registers instead.</summary>
public static class Stores
{
    public const string BuiltWithoutBackends =
        "GOLDEN_DATABASE_URL is set but this build has no backend clients: reference Backends and register its store";

    public static IItemStore Default(IConfiguration config) =>
        string.IsNullOrEmpty(config["GOLDEN_DATABASE_URL"])
            ? new InMemoryItemStore()
            : throw new InvalidOperationException(BuiltWithoutBackends);
}

public partial class Program { }
