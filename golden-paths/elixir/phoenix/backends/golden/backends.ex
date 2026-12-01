# GENERATED from golden-paths-shared/elixir/backends/golden/backends.ex by scripts/sync-golden-shared.sh: edit the source, not this copy.
# The real backends (B267; per ECOSYSTEM, not per framework). Compiled ONLY under MIX_ENV=integration (each path's
# elixirc_paths), with their `only: :integration` clients, so a release never carries them; Golden.Stores refuses a
# configured backend without them. Composed from the env:
#
#   GOLDEN_DATABASE_URL     Postgres  -> PostgresStore   (the source of truth; migrates its table on open)
#   GOLDEN_VALKEY_URL       Valkey    -> CachedStore     (read-through cache for get)
#   GOLDEN_KAFKA_BOOTSTRAP  Redpanda  -> EventingStore   (publishes item.created to GOLDEN_KAFKA_TOPIC; brod)
#   GOLDEN_S3_ENDPOINT      MinIO     -> AttachmentStore (bucket, keys and region are config, never a literal)
#
# Proven only against real backends (integration/, the integration-elixir CI step), never a mock.
#
# SOURCE: golden-paths-shared/elixir/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
defmodule Golden.Backends do
  @moduledoc false

  @doc "The advisory-lock key the items migration holds; the same constant in every ecosystem's store (\"golden\")."
  def migration_lock, do: 0x676F6C64656E

  def compose(env) do
    store = Golden.Backends.PostgresStore.new(Map.fetch!(env, "GOLDEN_DATABASE_URL"))

    store =
      case Map.get(env, "GOLDEN_VALKEY_URL", "") do
        "" -> store
        url -> Golden.Backends.CachedStore.new(store, url)
      end

    case Map.get(env, "GOLDEN_KAFKA_BOOTSTRAP", "") do
      "" -> store
      bootstrap -> Golden.Backends.EventingStore.new(store, bootstrap, topic(env))
    end
  end

  defp topic(env), do: if((t = Map.get(env, "GOLDEN_KAFKA_TOPIC", "")) == "", do: "items", else: t)

  @doc "A unique registered name for one store's process."
  def name(kind), do: :"golden_#{kind}_#{System.unique_integer([:positive])}"
end

defmodule Golden.Backends.PostgresStore do
  @moduledoc "The ItemStore on Postgres (Postgrex). One connection: a template, not a pool tuning guide."
  @behaviour Golden.ItemStore

  @items_table """
  CREATE TABLE IF NOT EXISTS items (
      id   BIGSERIAL PRIMARY KEY,
      name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 64),
      tags TEXT[] NOT NULL DEFAULT '{}'
  )
  """

  def new(url), do: {__MODULE__, %{url: url, name: Golden.Backends.name(:postgres)}}

  @doc "A postgresql:// URL as Postgrex options."
  def options(url) do
    uri = URI.parse(url)
    [user, password] = (uri.userinfo || ":") |> String.split(":", parts: 2) |> Enum.map(&URI.decode/1)
    [hostname: uri.host, port: uri.port || 5432, username: user, password: password,
     database: String.trim_leading(uri.path || "", "/"), pool_size: 1, backoff_type: :stop]
  end

  @impl true
  def open(%{url: url, name: name}) do
    {:ok, _} = Postgrex.start_link([name: name] ++ options(url))
    migrate(name)
  end

  @doc """
  Creates the items table under a transaction-scoped advisory lock: replicas that open at the same moment queue behind
  one another, because CREATE TABLE IF NOT EXISTS alone races (23505 / 42P07). Released at commit.
  """
  def migrate(conn) do
    {:ok, _} =
      Postgrex.transaction(conn, fn tx ->
        Postgrex.query!(tx, "SET LOCAL client_min_messages TO warning", [])
        Postgrex.query!(tx, "SELECT pg_advisory_xact_lock($1)", [Golden.Backends.migration_lock()])
        Postgrex.query!(tx, @items_table, [])
      end)

    :ok
  end

  @impl true
  def close(%{name: name}) do
    if pid = Process.whereis(name), do: GenServer.stop(pid)
    :ok
  end

  @impl true
  def create(%{name: name}, item_name, tags) do
    %{rows: [row]} = Postgrex.query!(name, "INSERT INTO items (name, tags) VALUES ($1, $2) RETURNING id, name, tags", [item_name, tags])
    item(row)
  end

  @impl true
  def get(%{name: name}, id) do
    case Postgrex.query!(name, "SELECT id, name, tags FROM items WHERE id = $1", [id]) do
      %{rows: [row]} -> item(row)
      _ -> nil
    end
  end

  @impl true
  def list(%{name: name}, limit, offset) do
    %{rows: rows} = Postgrex.query!(name, "SELECT id, name, tags FROM items ORDER BY id LIMIT $1 OFFSET $2", [limit, offset])
    Enum.map(rows, &item/1)
  end

  defp item([id, name, tags]), do: %Golden.Item{id: id, name: name, tags: tags}
end

defmodule Golden.Backends.CachedStore do
  @moduledoc "A read-through Valkey cache in front of another store (Redix speaks Valkey's protocol)."
  @behaviour Golden.ItemStore
  @ttl 60

  def new(inner, url), do: {__MODULE__, %{inner: inner, url: url, name: Golden.Backends.name(:valkey), hits: :counters.new(1, [])}}

  def hits({__MODULE__, %{hits: hits}}), do: :counters.get(hits, 1)

  @impl true
  def open(%{inner: inner, url: url, name: name}) do
    Golden.ItemStore.open(inner)
    {:ok, _} = Redix.start_link(url, name: name)
    {:ok, "PONG"} = Redix.command(name, ["PING"]) # fail at startup, not on the first request
    :ok
  end

  @impl true
  def close(%{inner: inner, name: name}) do
    if pid = Process.whereis(name), do: Redix.stop(pid)
    Golden.ItemStore.close(inner)
  end

  @impl true
  def create(%{inner: inner}, name, tags), do: Golden.ItemStore.create(inner, name, tags)
  @impl true
  def list(%{inner: inner}, limit, offset), do: Golden.ItemStore.list(inner, limit, offset)

  @impl true
  def get(%{inner: inner, name: name, hits: hits}, id) do
    key = "item:#{id}"

    case Redix.command!(name, ["GET", key]) do
      nil ->
        found = Golden.ItemStore.get(inner, id)
        if found, do: Redix.command!(name, ["SET", key, Jason.encode!(found), "EX", "#{@ttl}"])
        found

      cached ->
        :counters.add(hits, 1, 1)
        %{"id" => i, "name" => n, "tags" => t} = Jason.decode!(cached)
        %Golden.Item{id: i, name: n, tags: t}
    end
  end
end

defmodule Golden.Backends.EventingStore do
  @moduledoc """
  Publishes item.created to Kafka (Redpanda) after each create (brod, pure Erlang); an undelivered event is an error
  on that request, never silent.
  """
  @behaviour Golden.ItemStore

  def new(inner, bootstrap, topic), do: {__MODULE__, %{inner: inner, bootstrap: bootstrap, topic: topic, client: Golden.Backends.name(:kafka)}}

  @doc "host:port[,host:port] as brod's endpoints."
  def endpoints(bootstrap) do
    for hp <- String.split(bootstrap, ","), [host, port] = String.split(String.trim(hp), ":"), do: {String.to_charlist(host), String.to_integer(port)}
  end

  @impl true
  def open(%{inner: inner, bootstrap: bootstrap, topic: topic, client: client}) do
    Golden.ItemStore.open(inner)
    :ok = :brod.start_client(endpoints(bootstrap), client, auto_start_producers: true, allow_topic_auto_creation: true)
    :ok = :brod.start_producer(client, topic, required_acks: -1)
  end

  @impl true
  def close(%{inner: inner, client: client}) do
    :brod.stop_client(client)
    Golden.ItemStore.close(inner)
  end

  @impl true
  def get(%{inner: inner}, id), do: Golden.ItemStore.get(inner, id)
  @impl true
  def list(%{inner: inner}, limit, offset), do: Golden.ItemStore.list(inner, limit, offset)

  @impl true
  def create(%{inner: inner, topic: topic, client: client}, name, tags) do
    made = Golden.ItemStore.create(inner, name, tags)
    payload = Jason.encode!(%{type: "item.created", item: made})

    case :brod.produce_sync(client, topic, 0, "#{made.id}", payload) do
      :ok -> made
      {:error, reason} -> raise "item.created for #{made.id} was not delivered: #{inspect(reason)}"
    end
  end
end

defmodule Golden.Backends.S3Http do
  @moduledoc """
  ExAws's HTTP client over hackney 4. ExAws 2.7.0's own hackney adapter matches only {:ok, status, headers, body},
  and hackney 4 answers a HEAD (no body) with {:ok, status, headers}: every head_bucket crashed with a CaseClauseError
  (observed against MinIO, B267). This client answers both shapes.
  """
  @behaviour ExAws.Request.HttpClient

  @impl true
  def request(method, url, body \\ "", headers \\ [], http_opts \\ []) do
    case :hackney.request(method, url, headers, body, http_opts ++ [recv_timeout: 30_000, with_body: true]) do
      {:ok, status, headers, body} -> {:ok, %{status_code: status, headers: headers, body: body}}
      {:ok, status, headers} -> {:ok, %{status_code: status, headers: headers, body: ""}}
      {:error, reason} -> {:error, %{reason: reason}}
    end
  end
end

defmodule Golden.Backends.AttachmentStore do
  @moduledoc "An item's attachment in S3 (MinIO), keyed by item id (ExAws, over Golden.Backends.S3Http)."
  defstruct [:bucket, :config]

  def new(endpoint, bucket, access_key, secret_key, region) do
    uri = URI.parse(endpoint)

    config = [scheme: "#{uri.scheme}://", host: uri.host, port: uri.port, access_key_id: access_key,
              secret_access_key: secret_key, region: region, http_client: Golden.Backends.S3Http]

    %__MODULE__{bucket: bucket, config: config}
  end

  def ensure_bucket(%__MODULE__{bucket: bucket, config: config}) do
    case ExAws.request(ExAws.S3.head_bucket(bucket), config) do
      {:ok, _} -> :ok
      {:error, {:http_error, 404, _}} -> {:ok, _} = ExAws.request(ExAws.S3.put_bucket(bucket, config[:region]), config); :ok
    end
  end

  def put(%__MODULE__{bucket: bucket, config: config}, id, data) do
    {:ok, _} = ExAws.request(ExAws.S3.put_object(bucket, "items/#{id}", data), config)
    :ok
  end

  def get(%__MODULE__{bucket: bucket, config: config}, id) do
    {:ok, %{body: body}} = ExAws.request(ExAws.S3.get_object(bucket, "items/#{id}"), config)
    body
  end
end
