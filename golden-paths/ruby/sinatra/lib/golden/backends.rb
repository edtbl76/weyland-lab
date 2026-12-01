# GENERATED from golden-paths-shared/ruby/lib/golden/backends.rb by scripts/sync-golden-shared.sh: edit the source, not this copy.
# frozen_string_literal: true

# The real backends (B266; per ECOSYSTEM, not per framework). The gems sit in the Gemfile's optional `integration`
# group, so the image never carries them; Golden.store_from_env loads this file only when GOLDEN_DATABASE_URL is set,
# and refuses to start if the gems are missing. Composed from the env:
#
#   GOLDEN_DATABASE_URL     Postgres  -> PostgresItemStore (the source of truth; migrates its table on open)
#   GOLDEN_VALKEY_URL       Valkey    -> CachedItemStore   (read-through cache for get)
#   GOLDEN_KAFKA_BOOTSTRAP  Redpanda  -> EventingItemStore (publishes item.created to GOLDEN_KAFKA_TOPIC)
#   GOLDEN_S3_ENDPOINT      MinIO     -> AttachmentStore   (bucket, keys and region are config, never a literal)
#
# Proven only against real backends (integration/, the integration-ruby CI step), never a mock.
#
# SOURCE: golden-paths-shared/ruby/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
require "pg"
require "redis"
require "rdkafka"
require "aws-sdk-s3"

module Golden
  module Backends
    # The advisory-lock key the items migration holds; the same constant in every ecosystem's store ("golden").
    MIGRATION_LOCK = 0x676F6C64656E

    ITEMS_TABLE = <<~SQL
      CREATE TABLE IF NOT EXISTS items (
          id   BIGSERIAL PRIMARY KEY,
          name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 64),
          tags TEXT[] NOT NULL DEFAULT '{}'
      )
    SQL

    # The ItemStore on Postgres (pg). One connection, serialised: a template, not a pool tuning guide.
    class PostgresItemStore
      def initialize(url)
        @url = url
        @lock = Mutex.new
      end

      def open
        @conn = PG.connect(@url)
        @conn.exec("SET client_min_messages TO warning") # no "already exists, skipping" notice on every open
        @conn.type_map_for_results = PG::BasicTypeMapForResults.new(@conn)
        Backends.migrate(@conn)
      end

      def close
        @conn&.close
        @conn = nil
      end

      def create(name, tags)
        row = query("INSERT INTO items (name, tags) VALUES ($1, $2) RETURNING id, name, tags",
                    [name, encode(tags)]).first
        item(row)
      end

      def get(id)
        row = query("SELECT id, name, tags FROM items WHERE id = $1", [id]).first
        row && item(row)
      end

      def list(limit, offset)
        query("SELECT id, name, tags FROM items ORDER BY id LIMIT $1 OFFSET $2", [limit, offset]).map { |r| item(r) }
      end

      private

      def query(sql, params)
        raise "postgres: not open" unless @conn

        @lock.synchronize { @conn.exec_params(sql, params) }
      end

      def encode(tags) = PG::TextEncoder::Array.new.encode(tags)

      def item(row) = Item.new(id: row["id"], name: row["name"], tags: row["tags"])
    end

    # Creates the items table under a transaction-scoped advisory lock: replicas that open at the same moment queue
    # behind one another, because CREATE TABLE IF NOT EXISTS alone races (23505 / 42P07). Released at commit.
    def self.migrate(conn)
      conn.transaction do |c|
        c.exec_params("SELECT pg_advisory_xact_lock($1)", [MIGRATION_LOCK])
        c.exec(ITEMS_TABLE)
      end
    end

    # A read-through Valkey cache in front of another store (redis-rb speaks Valkey's protocol).
    class CachedItemStore
      attr_reader :hits

      def initialize(inner, url, ttl: 60)
        @inner = inner
        @url = url
        @ttl = ttl
        @hits = 0
      end

      def open
        @inner.open
        @valkey = Redis.new(url: @url)
        @valkey.ping # fail at startup, not on the first request
      end

      def close
        @valkey&.close
        @inner.close
      end

      def create(name, tags) = @inner.create(name, tags)
      def list(limit, offset) = @inner.list(limit, offset)

      def get(id)
        key = "item:#{id}"
        if (cached = @valkey.get(key))
          @hits += 1
          return Item.new(**JSON.parse(cached, symbolize_names: true))
        end
        found = @inner.get(id)
        @valkey.set(key, found.to_json, ex: @ttl) if found
        found
      end
    end

    # Publishes item.created to Kafka (Redpanda) after each create (rdkafka); an undelivered event is an error on that
    # request, never silent.
    class EventingItemStore
      def initialize(inner, bootstrap, topic)
        @inner = inner
        @bootstrap = bootstrap
        @topic = topic
      end

      def open
        @inner.open
        @producer = Rdkafka::Config.new("bootstrap.servers": @bootstrap, "acks": "all",
                                        "message.timeout.ms": 15_000).producer
      end

      def close
        @producer&.close
        @inner.close
      end

      def get(id) = @inner.get(id)
      def list(limit, offset) = @inner.list(limit, offset)

      def create(name, tags)
        made = @inner.create(name, tags)
        payload = { type: "item.created", item: made.to_h }.to_json
        @producer.produce(topic: @topic, key: made.id.to_s, payload: payload).wait(max_wait_timeout_ms: 15_000)
        made
      rescue Rdkafka::RdkafkaError => e
        raise "item.created for #{made&.id} was not delivered: #{e.message}"
      end
    end

    # An item's attachment in S3 (MinIO), keyed by item id.
    class AttachmentStore
      def initialize(endpoint:, bucket:, access_key:, secret_key:, region:)
        @bucket = bucket
        @s3 = Aws::S3::Client.new(endpoint: endpoint, region: region, force_path_style: true,
                                  access_key_id: access_key, secret_access_key: secret_key)
      end

      def ensure_bucket
        @s3.head_bucket(bucket: @bucket)
      rescue Aws::S3::Errors::NotFound, Aws::S3::Errors::NoSuchBucket
        @s3.create_bucket(bucket: @bucket)
      end

      def put(id, data) = @s3.put_object(bucket: @bucket, key: "items/#{id}", body: data)

      def get(id) = @s3.get_object(bucket: @bucket, key: "items/#{id}").body.read
    end

    # The composed store the env asks for, on Postgres.
    def self.compose(env)
      store = PostgresItemStore.new(env.fetch("GOLDEN_DATABASE_URL"))
      valkey = env.fetch("GOLDEN_VALKEY_URL", "")
      store = CachedItemStore.new(store, valkey) unless valkey.empty?
      bootstrap = env.fetch("GOLDEN_KAFKA_BOOTSTRAP", "")
      unless bootstrap.empty?
        topic = env.fetch("GOLDEN_KAFKA_TOPIC", "")
        store = EventingItemStore.new(store, bootstrap, topic.empty? ? "items" : topic)
      end
      store
    end
  end
end
