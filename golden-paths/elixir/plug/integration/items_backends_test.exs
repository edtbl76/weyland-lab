# GENERATED from golden-paths-shared/elixir/integration/items_backends_test.exs by scripts/sync-golden-shared.sh: edit the source, not this copy.
# Deep contract v2, integration tier (B267): the shared adapters against REAL Postgres, Valkey, Redpanda and MinIO.
# Outside test/, so `mix test` never collects it; MIX_ENV=integration (the integration-elixir CI step) runs it. A
# missing backend setting FAILS: never "passed". The path's own API on Postgres is integration/api_postgres_test.exs.
#
# SOURCE: golden-paths-shared/elixir/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
defmodule Golden.ItemsBackendsTest do
  use ExUnit.Case, async: false
  import Golden.BackendSettings
  alias Golden.Backends.{AttachmentStore, CachedStore, EventingStore, PostgresStore}

  test "Postgres stores items across a reopen" do
    store = PostgresStore.new(database())
    Golden.ItemStore.open(store)
    made = Golden.ItemStore.create(store, "pg-item", ["x"])
    assert Golden.ItemStore.get(store, made.id) == made
    Golden.ItemStore.close(store)
    again = PostgresStore.new(database())
    Golden.ItemStore.open(again)
    assert Golden.ItemStore.get(again, made.id) == made
    Golden.ItemStore.close(again)
  end

  test "Valkey serves the second read" do
    store = CachedStore.new(PostgresStore.new(database()), setting("GOLDEN_VALKEY_URL"))
    Golden.ItemStore.open(store)
    made = Golden.ItemStore.create(store, "cached", ["a", "b"])
    assert {Golden.ItemStore.get(store, made.id), CachedStore.hits(store)} == {made, 0} # Postgres, then cached
    assert {Golden.ItemStore.get(store, made.id), CachedStore.hits(store)} == {made, 1} # Valkey
    Golden.ItemStore.close(store)
  end

  test "Redpanda receives item.created" do
    bootstrap = setting("GOLDEN_KAFKA_BOOTSTRAP")
    topic = "items-#{System.unique_integer([:positive])}"
    store = EventingStore.new(PostgresStore.new(database()), bootstrap, topic)
    Golden.ItemStore.open(store)
    made = Golden.ItemStore.create(store, "evented", [])
    Golden.ItemStore.close(store)

    {:ok, {_high_watermark, messages}} = :brod.fetch(EventingStore.endpoints(bootstrap), topic, 0, 0)
    refute messages == [], "no item.created event in #{topic}"
    # a kafka_message record: {:kafka_message, offset, key, value, ts_type, ts, headers}
    assert Jason.decode!(elem(hd(messages), 3)) == %{"type" => "item.created", "item" => Jason.decode!(Jason.encode!(made))}
  end

  test "MinIO stores and returns an attachment" do
    attachments =
      AttachmentStore.new(setting("GOLDEN_S3_ENDPOINT"), System.get_env("GOLDEN_S3_BUCKET", "golden-items"),
        setting("GOLDEN_S3_ACCESS_KEY"), setting("GOLDEN_S3_SECRET_KEY"), System.get_env("GOLDEN_S3_REGION", "us-east-1"))

    AttachmentStore.ensure_bucket(attachments)
    AttachmentStore.put(attachments, 7, "attachment-bytes")
    assert AttachmentStore.get(attachments, 7) == "attachment-bytes"
  end

  test "the composed store comes from the env" do
    database()
    assert {EventingStore, _} = Golden.Stores.from_env(System.get_env())
    assert {Golden.InMemoryStore, _} = Golden.Stores.from_env(%{})
  end

  # Replicas open the store at the same moment: proven on a database of its own (the race starts from no table).
  # CREATE TABLE IF NOT EXISTS alone fails one opener (23505 / 42P07); the advisory lock serialises them.
  test "concurrent opens migrate the table once" do
    {:ok, admin} = Postgrex.start_link(PostgresStore.options(database()))
    # a constant name (an identifier cannot be a bind parameter); a leftover from a killed run is dropped first
    Postgrex.query!(admin, "DROP DATABASE IF EXISTS golden_race_elixir WITH (FORCE)", [])
    Postgrex.query!(admin, "CREATE DATABASE golden_race_elixir", [])

    try do
      race_url = String.replace(database(), ~r{/[^/]*\z}, "/golden_race_elixir")

      results =
        1..8
        |> Enum.map(fn _ ->
          Task.async(fn ->
            Process.flag(:trap_exit, true)
            store = PostgresStore.new(race_url)

            try do
              Golden.ItemStore.open(store)
              Golden.ItemStore.close(store)
              :ok
            rescue
              e -> {:error, Exception.message(e)}
            end
          end)
        end)
        |> Task.await_many(60_000)

      assert Enum.reject(results, &(&1 == :ok)) == [], "a concurrent open failed"
    after
      Postgrex.query!(admin, "DROP DATABASE IF EXISTS golden_race_elixir WITH (FORCE)", [])
    end
  end
end
