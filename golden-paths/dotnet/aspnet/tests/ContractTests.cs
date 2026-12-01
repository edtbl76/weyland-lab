// Golden-path self-test (.NET / ASP.NET Core): the minimal contract and deep contract v2 (C1-C11), one test per row,
// driving the REAL app in-process through WebApplicationFactory<Program> (C9), and over real Kestrel for the drain and
// the start/stop.
using System.Collections.Concurrent;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Golden;
using OpenTelemetry.Trace;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Extensions.DependencyInjection;
using Xunit;

/// <summary>A fresh app per test: its own store, log capture and settings.</summary>
public sealed class Harness : IAsyncDisposable
{
    public WebApplicationFactory<Program> Factory { get; }
    public HttpClient Client { get; }
    public ConcurrentQueue<string> Lines { get; } = new();
    public IItemStore Store { get; }

    public Harness(IItemStore? store = null, Dictionary<string, string>? settings = null, bool kestrel = false)
    {
        Store = store ?? new InMemoryItemStore();
        var factory = new WebApplicationFactory<Program>().WithWebHostBuilder(b =>
        {
            b.UseSetting("GOLDEN_TEST_ROUTES", "1");
            if (kestrel)
            {
                // an ephemeral port: the aspnet/sdk images set ASPNETCORE_HTTP_PORTS=8080, which would otherwise win
                b.UseSetting("http_ports", "");
                b.UseSetting(WebHostDefaults.ServerUrlsKey, "http://127.0.0.1:0");
            }
            foreach (var (k, v) in settings ?? [])
            {
                b.UseSetting(k, v);
            }
            b.ConfigureTestServices(s =>
            {
                s.AddSingleton(Store);
                s.AddSingleton(new LogSink(Lines.Enqueue));
            });
        });
        if (kestrel)
        {
            factory.UseKestrel(0);
            factory.StartServer();
        }
        Factory = factory;
        Client = factory.CreateClient();
    }

    public string Logged => string.Join("\n", Lines);

    public async Task<(int Status, string Body, string? Rid)> Call(string method, string path, string? body = null, string? rid = null)
    {
        using var req = new HttpRequestMessage(new HttpMethod(method), path);
        if (body is not null)
        {
            req.Content = new StringContent(body, Encoding.UTF8, "application/json");
        }
        if (rid is not null)
        {
            req.Headers.Add(Api.RequestIdHeader, rid);
        }
        using var res = await Client.SendAsync(req);
        var text = (await res.Content.ReadAsStringAsync()).Trim();
        return ((int)res.StatusCode, text, res.Headers.TryGetValues(Api.RequestIdHeader, out var v) ? v.FirstOrDefault() : null);
    }

    public ValueTask DisposeAsync() => Factory.DisposeAsync();

    public static JsonElement Json(string s) => JsonDocument.Parse(s).RootElement;

    public static string Code(string body) => Json(body).GetProperty("error").GetProperty("code").GetString() ?? "";

    public static bool NamesField(string body, string field) =>
        Json(body).GetProperty("error").TryGetProperty("fields", out var f) && f.EnumerateArray().Any(x => x.GetProperty("field").GetString() == field);
}

/// <summary>A store whose every call fails (C3 + C7: a backend failure is the service's 500, never a crash).</summary>
public sealed class BrokenStore : IItemStore
{
    private static readonly Exception Detail = new InvalidOperationException("store detail: connection reset");
    public Task OpenAsync(CancellationToken ct = default) => Task.CompletedTask;
    public Task CloseAsync() => Task.CompletedTask;
    public Task<Item> CreateAsync(string name, string[] tags, CancellationToken ct = default) => Task.FromException<Item>(Detail);
    public Task<Item?> GetAsync(long id, CancellationToken ct = default) => Task.FromException<Item?>(Detail);
    public Task<IReadOnlyList<Item>> ListAsync(int limit, int offset, CancellationToken ct = default) => Task.FromException<IReadOnlyList<Item>>(Detail);
}

public class ContractTests
{
    [Fact]
    public async Task Health_is_ok()
    {
        await using var h = new Harness();
        var (status, body, _) = await h.Call("GET", "/health");
        Assert.Equal((200, "{\"status\":\"ok\"}"), (status, body));
    }

    [Fact]
    public async Task Hello_returns_the_known_payload()
    {
        await using var h = new Harness();
        var hello = Harness.Json((await h.Call("GET", "/hello")).Body);
        Assert.Equal("hello, weyland", hello.GetProperty("message").GetString());
        Assert.Equal(Service.Name, hello.GetProperty("service").GetString());
    }

    [Fact]
    public async Task Metrics_exposes_prometheus()
    {
        await using var h = new Harness();
        await h.Call("GET", "/hello");
        Assert.Contains("golden_hello_requests_total 1", (await h.Call("GET", "/metrics")).Body);
    }

    // C1
    [Fact]
    public async Task C1_create_get_and_list()
    {
        await using var h = new Harness();
        var made = await h.Call("POST", "/items", "{\"name\":\"widget\",\"tags\":[\"a\"]}");
        Assert.Equal((201, "{\"id\":1,\"name\":\"widget\",\"tags\":[\"a\"]}"), (made.Status, made.Body));
        Assert.Equal(made.Body, (await h.Call("GET", "/items/1")).Body);
        Assert.Equal("{\"items\":[{\"id\":1,\"name\":\"widget\",\"tags\":[\"a\"]}],\"limit\":20,\"offset\":0}", (await h.Call("GET", "/items")).Body);
    }

    [Fact]
    public async Task C1_limit_and_offset_page_the_list()
    {
        await using var h = new Harness();
        foreach (var n in new[] { "a", "b", "c" })
        {
            await h.Call("POST", "/items", $"{{\"name\":\"{n}\"}}");
        }
        Assert.Equal("{\"items\":[{\"id\":2,\"name\":\"b\",\"tags\":[]}],\"limit\":1,\"offset\":1}", (await h.Call("GET", "/items?limit=1&offset=1")).Body);
    }

    // C2
    [Theory]
    [InlineData("{\"name\":\"\"}", "name")]
    [InlineData("{\"name\":\"xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\"}", "name")]
    [InlineData("{\"tags\":[]}", "name")]
    [InlineData("{\"name\":\"ok\",\"tags\":[\"1\",\"2\",\"3\",\"4\",\"5\",\"6\"]}", "tags")]
    [InlineData("{\"name\":\"ok\",\"tags\":[1]}", "tags")]
    [InlineData("{\"name\":\"ok\",\"tags\":\"not-a-list\"}", "tags")]
    public async Task C2_an_invalid_body_is_a_422_naming_the_field(string body, string field)
    {
        await using var h = new Harness();
        var r = await h.Call("POST", "/items", body);
        Assert.True(r.Status == 422 && Harness.Code(r.Body) == "validation_failed" && Harness.NamesField(r.Body, field), $"{body} -> {r.Status} {r.Body}");
    }

    [Theory]
    [InlineData("/items?limit=0", "limit")]
    [InlineData("/items?limit=101", "limit")]
    [InlineData("/items?offset=-1", "offset")]
    [InlineData("/items?limit=x", "limit")]
    [InlineData("/items/abc", "id")]
    public async Task C2_an_invalid_query_or_id_is_a_422_naming_it(string path, string field)
    {
        await using var h = new Harness();
        var r = await h.Call("GET", path);
        Assert.True(r.Status == 422 && Harness.NamesField(r.Body, field), $"{path} -> {r.Status} {r.Body}");
    }

    [Fact]
    public async Task C2_malformed_json_is_a_422()
    {
        await using var h = new Harness();
        var r = await h.Call("POST", "/items", "{\"name\":");
        Assert.True(r.Status == 422 && Harness.Code(r.Body) == "validation_failed", $"{r.Status} {r.Body}");
    }

    // C3
    [Fact]
    public async Task C3_an_unknown_id_is_a_404_envelope_with_the_request_id()
    {
        await using var h = new Harness();
        var r = await h.Call("GET", "/items/999", rid: "rid-404");
        Assert.Equal((404, "{\"error\":{\"code\":\"not_found\",\"message\":\"item 999 not found\",\"request_id\":\"rid-404\"}}"), (r.Status, r.Body));
    }

    [Fact]
    public async Task C3_an_unknown_route_is_a_404_envelope()
    {
        await using var h = new Harness();
        var r = await h.Call("GET", "/nope", rid: "rid-nope");
        Assert.True(r.Status == 404 && Harness.Code(r.Body) == "not_found" && r.Body.Contains("rid-nope"), $"{r.Status} {r.Body}");
    }

    [Fact]
    public async Task C3_a_method_the_route_does_not_take_is_a_405_envelope()
    {
        await using var h = new Harness();
        var r = await h.Call("DELETE", "/health", rid: "rid-method");
        Assert.True(r.Status == 405 && Harness.Code(r.Body) == "method_not_allowed" && r.Body.Contains("rid-method"), $"{r.Status} {r.Body}");
    }

    [Fact]
    public async Task C3_an_unhandled_exception_is_a_500_that_hides_the_detail()
    {
        await using var h = new Harness();
        var r = await h.Call("GET", "/boom", rid: "rid-boom");
        Assert.True(r.Status == 500 && Harness.Code(r.Body) == "internal" && !r.Body.Contains("secret detail") && r.Body.Contains("rid-boom"), $"{r.Status} {r.Body}");
        Assert.Contains("secret detail", h.Logged);
        Assert.Equal(200, (await h.Call("GET", "/health")).Status); // still serving
    }

    [Fact]
    public async Task C3_a_store_failure_is_a_500_on_every_items_route()
    {
        await using var h = new Harness(new BrokenStore());
        foreach (var (method, path, body) in new[] { ("POST", "/items", "{\"name\":\"x\"}"), ("GET", "/items/1", null), ("GET", "/items", null) })
        {
            var r = await h.Call(method, path, body);
            Assert.True(r.Status == 500 && Harness.Code(r.Body) == "internal" && !r.Body.Contains("store detail"), $"{method} {path} -> {r.Status} {r.Body}");
        }
        Assert.Equal(3, Regex.Matches(h.Logged, "store detail").Count);
    }

    // C4
    [Fact]
    public async Task C4_the_request_id_is_echoed_or_generated()
    {
        await using var h = new Harness();
        Assert.Equal("abc-123", (await h.Call("GET", "/health", rid: "abc-123")).Rid);
        Assert.Matches("^[0-9a-f]{32}$", (await h.Call("GET", "/health")).Rid ?? "");
    }

    [Fact]
    public async Task C4_one_json_access_log_line_per_request()
    {
        await using var h = new Harness();
        await h.Call("GET", "/items/42", rid: "log-rid");
        var mine = h.Lines.Where(l => l.Contains("\"path\":\"/items/42\"")).ToList();
        Assert.Single(mine);
        Assert.Matches("^\\{\"method\":\"GET\",\"path\":\"/items/42\",\"status\":404,\"request_id\":\"log-rid\",\"duration_ms\":[0-9.]+\\}$", mine[0]);
    }

    // C5
    [Fact]
    public async Task C5_per_route_counter_and_histogram_by_template()
    {
        await using var h = new Harness();
        await h.Call("GET", "/items/12345");
        var text = (await h.Call("GET", "/metrics")).Body;
        Assert.Contains("http_requests_total{route=\"/items/{id}\",status=\"404\"} 1", text);
        Assert.Contains("http_request_duration_seconds_bucket{", text);
        Assert.DoesNotContain("route=\"/items/12345\"", text);
    }

    // C6
    [Fact]
    public async Task C6_the_greeting_shapes_hello()
    {
        await using var h = new Harness(settings: new() { ["GOLDEN_GREETING"] = "hi there" });
        Assert.Contains("hi there", (await h.Call("GET", "/hello")).Body);
    }

    [Fact]
    public async Task C6_an_empty_greeting_stops_startup()
    {
        var e = await Assert.ThrowsAnyAsync<Exception>(async () => { await using var h = new Harness(settings: new() { ["GOLDEN_GREETING"] = " " }); });
        Assert.Contains("GOLDEN_GREETING must not be empty", e.ToString());
    }

    [Fact]
    public async Task C6_a_backend_in_a_build_without_backends_stops_startup()
    {
        var e = await Assert.ThrowsAnyAsync<Exception>(async () =>
        {
            await using var factory = new WebApplicationFactory<Program>().WithWebHostBuilder(b => b.UseSetting("GOLDEN_DATABASE_URL", "postgresql://x"));
            factory.CreateClient();
        });
        Assert.Contains(Stores.BuiltWithoutBackends, e.ToString());
    }

    // C7
    [Fact]
    public async Task C7_the_injected_store_serves_the_routes()
    {
        var store = new InMemoryItemStore();
        await store.CreateAsync("pre-seeded", ["di"]);
        await using var h = new Harness(store);
        Assert.Contains("\"name\":\"pre-seeded\"", (await h.Call("GET", "/items/1")).Body);
    }

    // C8
    [Fact]
    public async Task C8_ready_is_503_until_ready_and_stopping_closes_the_store()
    {
        var store = new InMemoryItemStore();
        var h = new Harness(store);
        Assert.Equal(200, (await h.Call("GET", "/ready")).Status);
        h.Factory.Services.GetRequiredService<Readiness>().Ready = false;
        var r = await h.Call("GET", "/ready");
        Assert.True(r.Status == 503 && Harness.Code(r.Body) == "not_ready", $"{r.Status} {r.Body}");
        await h.DisposeAsync();
        Assert.True(store.Closed, "stopping closes the store");
    }

    [Fact]
    public async Task C8_the_service_serves_over_kestrel_then_stops_cleanly()
    {
        var store = new InMemoryItemStore();
        var h = new Harness(store, kestrel: true);
        Assert.StartsWith("http://", h.Client.BaseAddress?.ToString());
        Assert.Equal(200, (await h.Call("GET", "/ready")).Status);
        await h.DisposeAsync(); // what SIGTERM does
        Assert.True(store.Closed);
    }

    [Fact]
    public async Task C8_stopping_drains_an_in_flight_request_before_the_store_closes()
    {
        var store = new InMemoryItemStore();
        var h = new Harness(store, kestrel: true);
        var gate = h.Factory.Services.GetRequiredService<TestGate>();
        // a client of its own: the factory disposes the clients it made, which would cancel the request client-side
        using var own = new HttpClient { BaseAddress = h.Client.BaseAddress };
        var inFlight = own.GetStringAsync("/slow");
        await gate.Entered.Task.WaitAsync(TimeSpan.FromSeconds(30));
        var stopping = h.DisposeAsync().AsTask(); // SIGTERM
        await Task.Delay(200);
        Assert.False(store.Closed, "the store closed while a request was in flight");
        Assert.False(h.Factory.Services.GetRequiredService<Readiness>().Ready, "draining is not ready");
        gate.Release.TrySetResult();
        Assert.Equal("{\"done\":true}", (await inFlight.WaitAsync(TimeSpan.FromSeconds(30))).Trim());
        await stopping.WaitAsync(TimeSpan.FromSeconds(30));
        Assert.True(store.Closed, "the store closes after the drain");
    }

    // C10
    [Fact]
    public async Task C10_the_openapi_document_describes_the_items_routes()
    {
        await using var h = new Harness();
        var r = await h.Call("GET", "/openapi/v1.json");
        Assert.Equal(200, r.Status);
        var paths = Harness.Json(r.Body).GetProperty("paths");
        Assert.True(paths.TryGetProperty("/items", out _) && paths.TryGetProperty("/items/{id}", out _), r.Body);
    }

    // C11
    [Fact]
    public async Task C11_no_endpoint_is_no_tracing()
    {
        await using var h = new Harness();
        Assert.Null(h.Factory.Services.GetService<OpenTelemetry.Trace.TracerProvider>());
    }

    [Fact]
    public async Task C11_a_request_exports_a_server_span_over_otlp_http()
    {
        var (url, received) = OtlpReceiver.Start();
        var h = new Harness(settings: new() { ["OTEL_EXPORTER_OTLP_ENDPOINT"] = url });
        Assert.Equal(200, (await h.Call("GET", "/health")).Status);
        // The server span can end a moment after the client has its response (CI #765 lost it to a dispose that
        // flushed first), so flush until the receiver has it, against a deadline.
        var provider = h.Factory.Services.GetRequiredService<OpenTelemetry.Trace.TracerProvider>();
        var deadline = DateTime.UtcNow.AddSeconds(20);
        while (!received.Task.IsCompleted && DateTime.UtcNow < deadline)
        {
            provider.ForceFlush(2000);
            await Task.WhenAny(received.Task, Task.Delay(200));
        }
        await h.DisposeAsync();
        var body = await received.Task.WaitAsync(TimeSpan.FromSeconds(1));
        Assert.Contains(Service.Name, body);
        Assert.Contains("GET /health", body);
    }
}

/// <summary>A one-shot OTLP/HTTP receiver: the first body POSTed to /v1/traces completes the task.</summary>
public static class OtlpReceiver
{
    public static (string Url, TaskCompletionSource<string> Received) Start()
    {
        var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        var received = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
        _ = Task.Run(async () =>
        {
            while (!received.Task.IsCompleted)
            {
                using var client = await listener.AcceptTcpClientAsync();
                var stream = client.GetStream();
                var buf = new List<byte>();
                var chunk = new byte[8192];
                int head = -1, length = 0;
                while (head < 0 || buf.Count < head + length)
                {
                    var n = await stream.ReadAsync(chunk);
                    if (n == 0) break;
                    buf.AddRange(chunk.AsSpan(0, n).ToArray());
                    if (head < 0)
                    {
                        var text = Encoding.Latin1.GetString(buf.ToArray());
                        var i = text.IndexOf("\r\n\r\n", StringComparison.Ordinal);
                        if (i >= 0)
                        {
                            head = i + 4;
                            var m = Regex.Match(text[..i], "content-length:\\s*(\\d+)", RegexOptions.IgnoreCase);
                            length = m.Success ? int.Parse(m.Groups[1].Value) : 0;
                        }
                    }
                }
                await stream.WriteAsync("HTTP/1.1 200 OK\r\ncontent-length: 0\r\nconnection: close\r\n\r\n"u8.ToArray());
                var all = Encoding.Latin1.GetString(buf.ToArray());
                if (head > 0 && all.Contains("/v1/traces"))
                {
                    received.TrySetResult(all[head..]);
                }
            }
            listener.Stop();
        });
        return ($"http://127.0.0.1:{((IPEndPoint)listener.LocalEndpoint).Port}", received);
    }
}
