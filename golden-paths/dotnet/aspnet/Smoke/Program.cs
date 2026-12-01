// The deep contract v2 smoke sequence (B266; the .NET twin of v2_smoke.py): starts the server given as its arguments,
// waits for /ready, then runs /hello, create -> get -> list -> 404 envelope -> 422 envelope -> X-Request-ID echo.
// Exit 0 every step held, 1 with the first failing step, 2 usage.
using System.Diagnostics;
using System.Text;
using System.Text.Json;

if (args.Length < 1)
{
    Console.Error.WriteLine("usage: Smoke <server command...>");
    return 2;
}
var port = Environment.GetEnvironmentVariable("PORT") is { Length: > 0 } p ? p : "8080";
var http = new HttpClient { BaseAddress = new Uri($"http://127.0.0.1:{port}"), Timeout = TimeSpan.FromSeconds(5) };
using var server = Process.Start(new ProcessStartInfo(args[0], args[1..]) { UseShellExecute = false });
if (server is null)
{
    Console.Error.WriteLine("SMOKE FAIL: cannot start the server");
    return 1;
}

async Task<(int Status, string Body, string? Rid)> Call(string method, string path, string? body = null, string? rid = null)
{
    using var req = new HttpRequestMessage(new HttpMethod(method), path);
    if (body is not null)
    {
        req.Content = new StringContent(body, Encoding.UTF8, "application/json");
    }
    if (rid is not null)
    {
        req.Headers.Add("X-Request-ID", rid);
    }
    using var res = await http.SendAsync(req);
    return ((int)res.StatusCode, (await res.Content.ReadAsStringAsync()).Trim(),
        res.Headers.TryGetValues("X-Request-ID", out var v) ? v.FirstOrDefault() : null);
}

static string Code(string body) =>
    JsonDocument.Parse(body).RootElement.TryGetProperty("error", out var e) ? e.GetProperty("code").GetString() ?? "" : "";

async Task<string?> Sequence()
{
    var hello = await Call("GET", "/hello");
    if (hello.Status != 200 || !hello.Body.Contains("\"message\":\"hello, weyland\""))
    {
        return $"/hello returned {hello.Status} {hello.Body}";
    }
    var made = await Call("POST", "/items", "{\"name\":\"smoke\",\"tags\":[\"v2\"]}");
    if (made.Status != 201)
    {
        return $"create returned {made.Status} {made.Body}";
    }
    var id = JsonDocument.Parse(made.Body).RootElement.GetProperty("id").GetInt64();
    var got = await Call("GET", $"/items/{id}");
    if (got.Status != 200 || got.Body != made.Body)
    {
        return $"get returned {got.Status} {got.Body}";
    }
    var page = await Call("GET", "/items?limit=100");
    if (page.Status != 200 || !page.Body.Contains(made.Body))
    {
        return $"list returned {page.Status} {page.Body}";
    }
    var missing = await Call("GET", "/items/999999999");
    if (missing.Status != 404 || Code(missing.Body) != "not_found")
    {
        return $"unknown item returned {missing.Status} {missing.Body}";
    }
    var invalid = await Call("POST", "/items", "{\"name\":\"\"}");
    if (invalid.Status != 422 || Code(invalid.Body) != "validation_failed")
    {
        return $"invalid body returned {invalid.Status} {invalid.Body}";
    }
    var echoed = await Call("GET", "/health", rid: "smoke-rid");
    return echoed.Rid == "smoke-rid" ? null : $"X-Request-ID was not echoed (got {echoed.Rid})";
}

string? problem = "/ready never became ready";
for (var i = 0; i < 60; i++)
{
    if (server.HasExited)
    {
        problem = $"server exited during startup ({server.ExitCode})";
        break;
    }
    try
    {
        if ((await Call("GET", "/ready")).Status == 200)
        {
            problem = await Sequence();
            break;
        }
    }
    catch (HttpRequestException)
    {
        // not listening yet
    }
    await Task.Delay(500);
}
if (!server.HasExited)
{
    server.Kill(entireProcessTree: true);
}
if (problem is not null)
{
    Console.Error.WriteLine($"SMOKE FAIL: {problem}");
    return 1;
}
Console.WriteLine("SMOKE OK: image serves — /ready, /hello and the deep contract v2 sequence");
return 0;
