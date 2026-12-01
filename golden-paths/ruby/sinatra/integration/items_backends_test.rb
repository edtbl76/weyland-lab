# GENERATED from golden-paths-shared/ruby/integration/items_backends_test.rb by scripts/sync-golden-shared.sh: edit the source, not this copy.
# frozen_string_literal: true

# Deep contract v2, integration tier (B266): the shared adapters against REAL Postgres, Valkey, Redpanda and MinIO, and
# this path's own API on Postgres. Outside test/, so `rake test` never collects it; `rake test:integration` (the
# integration-ruby CI step, BUNDLE_WITH=integration) runs it. A missing backend setting FAILS: never "passed".
#
# SOURCE: golden-paths-shared/ruby/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
require_relative "../test/test_helper"
require_relative "../lib/golden/backends"

module BackendSettings
  REQUIRED = %w[GOLDEN_DATABASE_URL GOLDEN_VALKEY_URL GOLDEN_KAFKA_BOOTSTRAP GOLDEN_S3_ENDPOINT GOLDEN_S3_ACCESS_KEY
                GOLDEN_S3_SECRET_KEY].freeze

  def setting(key)
    missing = REQUIRED.select { |k| ENV.fetch(k, "").empty? }
    unless missing.empty?
      flunk "integration tier: backend settings missing #{missing}; " \
            "refusing to run (an unchecked backend is never 'passed')"
    end
    ENV.fetch(key)
  end

  def database = setting("GOLDEN_DATABASE_URL")
end

class ItemsBackendsTest < Minitest::Test
  include BackendSettings

  def test_postgres_stores_items_across_a_reopen
    store = Golden::Backends::PostgresItemStore.new(database)
    store.open
    made = store.create("pg-item", ["x"])
    assert_equal made, store.get(made.id)
    store.close
    again = Golden::Backends::PostgresItemStore.new(database)
    again.open
    assert_equal made, again.get(made.id)
    again.close
  end

  def test_valkey_serves_the_second_read
    store = Golden::Backends::CachedItemStore.new(Golden::Backends::PostgresItemStore.new(database),
                                                  setting("GOLDEN_VALKEY_URL"))
    store.open
    made = store.create("cached", %w[a b])
    assert_equal [made, 0], [store.get(made.id), store.hits] # Postgres, then cached
    assert_equal [made, 1], [store.get(made.id), store.hits] # Valkey
    store.close
  end

  def test_redpanda_receives_item_created
    bootstrap = setting("GOLDEN_KAFKA_BOOTSTRAP")
    topic = "items-#{SecureRandom.hex(4)}"
    store = Golden::Backends::EventingItemStore.new(Golden::Backends::PostgresItemStore.new(database), bootstrap, topic)
    store.open
    made = store.create("evented", [])
    store.close
    consumer = Rdkafka::Config.new("bootstrap.servers": bootstrap, "group.id": "golden-test-#{SecureRandom.hex(4)}",
                                   "auto.offset.reset": "earliest").consumer
    consumer.subscribe(topic)
    message = nil
    deadline = Time.now + 30
    message = consumer.poll(500) until message || Time.now > deadline
    refute_nil message, "no item.created event within 30s"
    assert_equal({ "type" => "item.created", "item" => JSON.parse(made.to_json) }, JSON.parse(message.payload))
  ensure
    consumer&.close
  end

  def test_minio_stores_and_returns_an_attachment
    att = Golden::Backends::AttachmentStore.new(
      endpoint: setting("GOLDEN_S3_ENDPOINT"), bucket: ENV.fetch("GOLDEN_S3_BUCKET", "golden-items"),
      access_key: setting("GOLDEN_S3_ACCESS_KEY"), secret_key: setting("GOLDEN_S3_SECRET_KEY"),
      region: ENV.fetch("GOLDEN_S3_REGION", "us-east-1")
    )
    att.ensure_bucket
    att.put(7, "attachment-bytes")
    assert_equal "attachment-bytes", att.get(7)
  end

  def test_the_composed_store_comes_from_env
    database
    assert_kind_of Golden::Backends::EventingItemStore, Golden.store_from_env(ENV)
    assert_kind_of Golden::InMemoryItemStore, Golden.store_from_env({})
  end

  # Replicas open the store at the same moment: proven on a database of its own (the race starts from no table).
  # CREATE TABLE IF NOT EXISTS alone fails one opener (23505 / 42P07); the advisory lock serialises them.
  def test_concurrent_opens_migrate_the_table_once
    admin = PG.connect(database)
    admin.exec("SET client_min_messages TO warning")
    # a constant name (an identifier cannot be a bind parameter); a leftover from a killed run is dropped first
    admin.exec("DROP DATABASE IF EXISTS golden_race_ruby WITH (FORCE)")
    admin.exec("CREATE DATABASE golden_race_ruby")
    race_url = database.sub(%r{/[^/]*\z}, "/golden_race_ruby")
    errors = Queue.new
    Array.new(8) do
      Thread.new do
        store = Golden::Backends::PostgresItemStore.new(race_url)
        store.open
        store.close
      rescue StandardError => e
        errors << e
      end
    end.each(&:join)
    assert errors.empty?, "a concurrent open failed: #{errors.pop unless errors.empty?}"
  ensure
    admin&.exec("DROP DATABASE IF EXISTS golden_race_ruby WITH (FORCE)")
    admin&.close
  end
end

# This path's own API on Postgres: an item created through the API is read back through a NEW runtime on a NEW
# connection, so the API is on the database, not on memory.
class ApiPostgresTest < Minitest::Test
  include BackendSettings
  include Golden::ContractHelpers

  def golden_app = GOLDEN_APP.call

  def test_api_on_postgres
    fresh(store: Golden::Backends::PostgresItemStore.new(database))
    status, made, = call("POST", "/items", body: '{"name":"api-postgres","tags":["it"]}')
    assert_equal 201, status, made
    Golden.runtime.close!
    fresh(store: Golden::Backends::PostgresItemStore.new(database))
    status, got, = call("GET", "/items/#{JSON.parse(made)['id']}")
    assert_equal [200, JSON.parse(made)], [status, JSON.parse(got)]
    Golden.runtime.close!
  end
end
