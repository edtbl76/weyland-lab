// Deep contract v2, integration tier (B266): the backends against REAL Postgres, Valkey, Redpanda and MinIO, and this
// path's own API on Postgres. A missing backend setting FAILS the run: an unchecked backend is never "passed".
using System.Text;
using System.Text.Json;
using Confluent.Kafka;
using Golden;
using Golden.Backends;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Extensions.DependencyInjection;
using Npgsql;
using Xunit;

public class BackendsTests
{
    private static readonly string[] Required =
        ["GOLDEN_DATABASE_URL", "GOLDEN_VALKEY_URL", "GOLDEN_KAFKA_BOOTSTRAP", "GOLDEN_S3_ENDPOINT", "GOLDEN_S3_ACCESS_KEY", "GOLDEN_S3_SECRET_KEY"];

    private static string Setting(string key)
    {
        var missing = Required.Where(k => string.IsNullOrEmpty(Environment.GetEnvironmentVariable(k))).ToList();
        Assert.True(missing.Count == 0,
            $"integration tier: backend settings missing [{string.Join(", ", missing)}]; refusing to run (an unchecked backend is never 'passed')");
        return Environment.GetEnvironmentVariable(key) ?? "";
    }

    private static string Database => Setting("GOLDEN_DATABASE_URL");

    [Fact]
    public async Task Postgres_stores_items_across_a_reopen()
    {
        var store = new PostgresItemStore(Database);
        await store.OpenAsync();
        var made = await store.CreateAsync("pg-item", ["x"]);
        Assert.Equivalent(made, await store.GetAsync(made.Id));
        await store.CloseAsync();
        var again = new PostgresItemStore(Database);
        await again.OpenAsync();
        Assert.Equivalent(made, await again.GetAsync(made.Id));
        await again.CloseAsync();
    }

    [Fact]
    public async Task Valkey_serves_the_second_read()
    {
        var store = new CachedItemStore(new PostgresItemStore(Database), Setting("GOLDEN_VALKEY_URL"));
        await store.OpenAsync();
        var made = await store.CreateAsync("cached", ["a", "b"]);
        Assert.Equivalent(made, await store.GetAsync(made.Id));
        Assert.Equal(0, store.Hits); // Postgres, then cached
        Assert.Equivalent(made, await store.GetAsync(made.Id));
        Assert.Equal(1, store.Hits); // Valkey
        await store.CloseAsync();
    }

    [Fact]
    public async Task Redpanda_receives_item_created()
    {
        var bootstrap = Setting("GOLDEN_KAFKA_BOOTSTRAP");
        var topic = "items-" + Guid.NewGuid().ToString("N")[..8];
        var store = new EventingItemStore(new PostgresItemStore(Database), bootstrap, topic);
        await store.OpenAsync();
        var made = await store.CreateAsync("evented", []);
        await store.CloseAsync();
        using var consumer = new ConsumerBuilder<string, string>(new ConsumerConfig
        {
            BootstrapServers = bootstrap,
            GroupId = "golden-test-" + Guid.NewGuid().ToString("N")[..8],
            AutoOffsetReset = AutoOffsetReset.Earliest,
        }).Build();
        consumer.Subscribe(topic);
        var message = consumer.Consume(TimeSpan.FromSeconds(30));
        Assert.True(message is not null, "no item.created event within 30s");
        var got = JsonDocument.Parse(message.Message.Value).RootElement;
        Assert.Equal("item.created", got.GetProperty("type").GetString());
        Assert.Equal(made.Id, got.GetProperty("item").GetProperty("id").GetInt64());
        Assert.Equal(made.Name, got.GetProperty("item").GetProperty("name").GetString());
    }

    [Fact]
    public async Task Minio_stores_and_returns_an_attachment()
    {
        var bucket = Environment.GetEnvironmentVariable("GOLDEN_S3_BUCKET") is { Length: > 0 } b ? b : "golden-items";
        var region = Environment.GetEnvironmentVariable("GOLDEN_S3_REGION") is { Length: > 0 } r ? r : "us-east-1";
        var att = new AttachmentStore(Setting("GOLDEN_S3_ENDPOINT"), bucket, Setting("GOLDEN_S3_ACCESS_KEY"), Setting("GOLDEN_S3_SECRET_KEY"), region);
        await att.EnsureBucketAsync();
        await att.PutAsync(7, "attachment-bytes"u8.ToArray());
        Assert.Equal("attachment-bytes", Encoding.UTF8.GetString(await att.GetAsync(7)));
    }

    [Fact]
    public void The_composed_store_comes_from_env()
    {
        Assert.IsType<EventingItemStore>(BackendStores.FromEnv(k => k == "GOLDEN_DATABASE_URL" ? Database : Environment.GetEnvironmentVariable(k)));
        Assert.IsType<InMemoryItemStore>(BackendStores.FromEnv(_ => null));
    }

    /// <summary>Replicas open the store at the same moment: proven on a database of its own (the race starts from no
    /// table). CREATE TABLE IF NOT EXISTS alone fails one opener (23505 / 42P07); the advisory lock serialises them.</summary>
    [Fact]
    public async Task Concurrent_opens_migrate_the_table_once()
    {
        await using var admin = new NpgsqlConnection(PostgresItemStore.ConnectionString(Database));
        await admin.OpenAsync();
        // a constant name (an identifier cannot be a bind parameter); a leftover from a killed run is dropped first
        await new NpgsqlCommand("DROP DATABASE IF EXISTS golden_race_dotnet WITH (FORCE)", admin).ExecuteNonQueryAsync();
        await new NpgsqlCommand("CREATE DATABASE golden_race_dotnet", admin).ExecuteNonQueryAsync();
        try
        {
            var raceUrl = Database[..Database.LastIndexOf('/')] + "/golden_race_dotnet";
            var opens = Enumerable.Range(0, 8).Select(_ => Task.Run(async () =>
            {
                var store = new PostgresItemStore(raceUrl);
                await store.OpenAsync();
                await store.CloseAsync();
            }));
            await Task.WhenAll(opens);
        }
        finally
        {
            NpgsqlConnection.ClearAllPools();
            await new NpgsqlCommand("DROP DATABASE golden_race_dotnet WITH (FORCE)", admin).ExecuteNonQueryAsync();
        }
    }

    /// <summary>This path's own API on Postgres: an item created through the API is read back through a NEW app on a
    /// NEW connection, so the API is on the database, not on memory.</summary>
    [Fact]
    public async Task Api_on_postgres()
    {
        static WebApplicationFactory<Program> App(IItemStore store) => new WebApplicationFactory<Program>().WithWebHostBuilder(b =>
        {
            b.UseSetting("GOLDEN_DATABASE_URL", ""); // the default store's refusal stays out of this: the store is injected
            b.ConfigureTestServices(s => s.AddSingleton(store));
        });
        string made;
        long id;
        await using (var first = App(new PostgresItemStore(Database)))
        {
            using var res = await first.CreateClient().PostAsync("/items", new StringContent("{\"name\":\"api-postgres\",\"tags\":[\"it\"]}", Encoding.UTF8, "application/json"));
            made = (await res.Content.ReadAsStringAsync()).Trim();
            Assert.Equal(201, (int)res.StatusCode);
            id = JsonDocument.Parse(made).RootElement.GetProperty("id").GetInt64();
        }
        await using var second = App(new PostgresItemStore(Database));
        var got = (await second.CreateClient().GetStringAsync($"/items/{id}")).Trim();
        Assert.Equal(made, got);
    }
}
