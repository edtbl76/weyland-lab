// The real backends (B266), composed from the env:
//
//   GOLDEN_DATABASE_URL     Postgres  -> PostgresItemStore (the source of truth; migrates its table on open)
//   GOLDEN_VALKEY_URL       Valkey    -> CachedItemStore   (read-through cache for get)
//   GOLDEN_KAFKA_BOOTSTRAP  Redpanda  -> EventingItemStore (publishes item.created to GOLDEN_KAFKA_TOPIC)
//   GOLDEN_S3_ENDPOINT      MinIO     -> AttachmentStore   (bucket, keys and region are config, never a literal)
//
// Proven only against real backends (../IntegrationTests, the integration-dotnet CI step), never a mock.
using System.Text.Json;
using Amazon.S3;
using Amazon.S3.Model;
using Confluent.Kafka;
using Npgsql;
using StackExchange.Redis;

namespace Golden.Backends;

/// <summary>The ItemStore on Postgres (Npgsql). A data source (a small pool), not a tuning guide.</summary>
public sealed class PostgresItemStore(string url) : IItemStore
{
    /// <summary>The advisory-lock key the items migration holds; the same constant in every ecosystem's store ("golden").</summary>
    public const long MigrationLock = 0x676F6C64656E;

    private const string ItemsTable = """
        CREATE TABLE IF NOT EXISTS items (
            id   BIGSERIAL PRIMARY KEY,
            name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 64),
            tags TEXT[] NOT NULL DEFAULT '{}'
        )
        """;

    private NpgsqlDataSource? _source;

    private NpgsqlDataSource Source => _source ?? throw new InvalidOperationException("postgres: not open");

    /// <summary>libpq URLs (postgresql://user:pass@host:port/db) become an Npgsql connection string.</summary>
    public static string ConnectionString(string url)
    {
        if (!url.Contains("://", StringComparison.Ordinal))
        {
            return url;
        }
        var u = new Uri(url);
        var userInfo = u.UserInfo.Split(':', 2);
        var b = new NpgsqlConnectionStringBuilder
        {
            Host = u.Host,
            Port = u.Port > 0 ? u.Port : 5432,
            Database = u.AbsolutePath.TrimStart('/'),
            Username = Uri.UnescapeDataString(userInfo[0]),
        };
        if (userInfo.Length > 1)
        {
            b.Password = Uri.UnescapeDataString(userInfo[1]);
        }
        return b.ConnectionString;
    }

    public async Task OpenAsync(CancellationToken ct = default)
    {
        _source = NpgsqlDataSource.Create(ConnectionString(url));
        await Migrate(_source, ct);
    }

    /// <summary>Creates the items table under a transaction-scoped advisory lock: replicas that open at the same moment
    /// queue behind one another, because CREATE TABLE IF NOT EXISTS alone races (23505 / 42P07). Released at commit.</summary>
    public static async Task Migrate(NpgsqlDataSource source, CancellationToken ct = default)
    {
        await using var conn = await source.OpenConnectionAsync(ct);
        await using var tx = await conn.BeginTransactionAsync(ct);
        await using (var lockCmd = new NpgsqlCommand("SELECT pg_advisory_xact_lock(@key)", conn, tx))
        {
            lockCmd.Parameters.AddWithValue("key", MigrationLock);
            await lockCmd.ExecuteNonQueryAsync(ct);
        }
        await using (var create = new NpgsqlCommand(ItemsTable, conn, tx))
        {
            await create.ExecuteNonQueryAsync(ct);
        }
        await tx.CommitAsync(ct);
    }

    public async Task CloseAsync()
    {
        if (_source is not null)
        {
            await _source.DisposeAsync();
            _source = null;
        }
    }

    private static Item Read(NpgsqlDataReader r) => new(r.GetInt64(0), r.GetString(1), r.GetFieldValue<string[]>(2));

    public async Task<Item> CreateAsync(string name, string[] tags, CancellationToken ct = default)
    {
        await using var cmd = Source.CreateCommand("INSERT INTO items (name, tags) VALUES ($1, $2) RETURNING id, name, tags");
        cmd.Parameters.AddWithValue(name);
        cmd.Parameters.AddWithValue(tags);
        await using var r = await cmd.ExecuteReaderAsync(ct);
        await r.ReadAsync(ct);
        return Read(r);
    }

    public async Task<Item?> GetAsync(long id, CancellationToken ct = default)
    {
        await using var cmd = Source.CreateCommand("SELECT id, name, tags FROM items WHERE id = $1");
        cmd.Parameters.AddWithValue(id);
        await using var r = await cmd.ExecuteReaderAsync(ct);
        return await r.ReadAsync(ct) ? Read(r) : null;
    }

    public async Task<IReadOnlyList<Item>> ListAsync(int limit, int offset, CancellationToken ct = default)
    {
        await using var cmd = Source.CreateCommand("SELECT id, name, tags FROM items ORDER BY id LIMIT $1 OFFSET $2");
        cmd.Parameters.AddWithValue(limit);
        cmd.Parameters.AddWithValue(offset);
        await using var r = await cmd.ExecuteReaderAsync(ct);
        var items = new List<Item>();
        while (await r.ReadAsync(ct))
        {
            items.Add(Read(r));
        }
        return items;
    }
}

/// <summary>A read-through Valkey cache in front of another store (StackExchange.Redis speaks Valkey's protocol).</summary>
public sealed class CachedItemStore(IItemStore inner, string url) : IItemStore
{
    private ConnectionMultiplexer? _valkey;
    private int _hits;

    /// <summary>Reads served from Valkey.</summary>
    public int Hits => _hits;

    /// <summary>redis://host:port[/db] becomes a StackExchange.Redis configuration.</summary>
    public static string Configuration(string url)
    {
        if (!url.Contains("://", StringComparison.Ordinal))
        {
            return url;
        }
        var u = new Uri(url);
        var db = u.AbsolutePath.Trim('/');
        return $"{u.Host}:{(u.Port > 0 ? u.Port : 6379)}" + (db.Length > 0 ? $",defaultDatabase={db}" : "") + ",abortConnect=true";
    }

    public async Task OpenAsync(CancellationToken ct = default)
    {
        await inner.OpenAsync(ct);
        _valkey = await ConnectionMultiplexer.ConnectAsync(Configuration(url)); // fails at startup, not on the first request
    }

    public async Task CloseAsync()
    {
        if (_valkey is not null)
        {
            await _valkey.DisposeAsync();
        }
        await inner.CloseAsync();
    }

    public Task<Item> CreateAsync(string name, string[] tags, CancellationToken ct = default) => inner.CreateAsync(name, tags, ct);

    public async Task<Item?> GetAsync(long id, CancellationToken ct = default)
    {
        var db = (_valkey ?? throw new InvalidOperationException("valkey: not open")).GetDatabase();
        var key = $"item:{id}";
        var cached = await db.StringGetAsync(key);
        if (cached.HasValue && JsonSerializer.Deserialize<Item>(cached.ToString(), Api.Json) is { } hit)
        {
            Interlocked.Increment(ref _hits);
            return hit;
        }
        var found = await inner.GetAsync(id, ct);
        if (found is not null)
        {
            await db.StringSetAsync(key, JsonSerializer.Serialize(found, Api.Json), TimeSpan.FromMinutes(1));
        }
        return found;
    }

    public Task<IReadOnlyList<Item>> ListAsync(int limit, int offset, CancellationToken ct = default) => inner.ListAsync(limit, offset, ct);
}

/// <summary>Publishes item.created to Kafka (Redpanda) after each create; an undelivered event is an error on that
/// request, never silent.</summary>
public sealed class EventingItemStore(IItemStore inner, string bootstrap, string topic) : IItemStore
{
    private IProducer<string, string>? _producer;

    public async Task OpenAsync(CancellationToken ct = default)
    {
        await inner.OpenAsync(ct);
        _producer = new ProducerBuilder<string, string>(new ProducerConfig
        {
            BootstrapServers = bootstrap,
            Acks = Acks.All,
            MessageTimeoutMs = 15000,
        }).Build();
    }

    public async Task CloseAsync()
    {
        _producer?.Dispose();
        await inner.CloseAsync();
    }

    public async Task<Item> CreateAsync(string name, string[] tags, CancellationToken ct = default)
    {
        var made = await inner.CreateAsync(name, tags, ct);
        var value = JsonSerializer.Serialize(new { type = "item.created", item = made }, Api.Json);
        try
        {
            await (_producer ?? throw new InvalidOperationException("kafka: not open"))
                .ProduceAsync(topic, new Message<string, string> { Key = made.Id.ToString(), Value = value }, ct);
        }
        catch (ProduceException<string, string> e)
        {
            throw new InvalidOperationException($"item.created for {made.Id} was not delivered: {e.Error.Reason}", e);
        }
        return made;
    }

    public Task<Item?> GetAsync(long id, CancellationToken ct = default) => inner.GetAsync(id, ct);
    public Task<IReadOnlyList<Item>> ListAsync(int limit, int offset, CancellationToken ct = default) => inner.ListAsync(limit, offset, ct);
}

/// <summary>An item's attachment in S3 (MinIO), keyed by item id.</summary>
public sealed class AttachmentStore(string endpoint, string bucket, string accessKey, string secretKey, string region)
{
    private readonly AmazonS3Client _s3 = new(accessKey, secretKey, new AmazonS3Config
    {
        ServiceURL = endpoint,
        ForcePathStyle = true,
        AuthenticationRegion = region,
    });

    public async Task EnsureBucketAsync(CancellationToken ct = default)
    {
        var buckets = await _s3.ListBucketsAsync(ct);
        if (buckets.Buckets?.Any(b => b.BucketName == bucket) != true)
        {
            await _s3.PutBucketAsync(bucket, ct);
        }
    }

    public Task PutAsync(long id, byte[] data, CancellationToken ct = default) =>
        _s3.PutObjectAsync(new PutObjectRequest { BucketName = bucket, Key = $"items/{id}", InputStream = new MemoryStream(data) }, ct);

    public async Task<byte[]> GetAsync(long id, CancellationToken ct = default)
    {
        using var obj = await _s3.GetObjectAsync(bucket, $"items/{id}", ct);
        using var buffer = new MemoryStream();
        await obj.ResponseStream.CopyToAsync(buffer, ct);
        return buffer.ToArray();
    }
}

public static class BackendStores
{
    /// <summary>The composed store the env asks for; the in-memory store when no backend is configured.</summary>
    public static IItemStore FromEnv(Func<string, string?> env)
    {
        if (env("GOLDEN_DATABASE_URL") is not { Length: > 0 } database)
        {
            return new InMemoryItemStore();
        }
        IItemStore store = new PostgresItemStore(database);
        if (env("GOLDEN_VALKEY_URL") is { Length: > 0 } valkey)
        {
            store = new CachedItemStore(store, valkey);
        }
        if (env("GOLDEN_KAFKA_BOOTSTRAP") is { Length: > 0 } bootstrap)
        {
            store = new EventingItemStore(store, bootstrap, env("GOLDEN_KAFKA_TOPIC") is { Length: > 0 } t ? t : "items");
        }
        return store;
    }
}
