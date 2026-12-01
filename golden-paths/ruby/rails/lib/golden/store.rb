# GENERATED from golden-paths-shared/ruby/lib/golden/store.rb by scripts/sync-golden-shared.sh: edit the source, not this copy.
# frozen_string_literal: true

# C7: the item and the in-memory store (the default). Every store answers open/close/create/get/list.
#
# SOURCE: golden-paths-shared/ruby/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
module Golden
  Item = Struct.new(:id, :name, :tags, keyword_init: true) do
    def to_h
      { id: id, name: name, tags: tags }
    end

    def to_json(*args)
      to_h.to_json(*args)
    end
  end

  # The default store: no backend, so the template runs anywhere.
  class InMemoryItemStore
    def initialize
      @lock = Mutex.new
      @items = {}
      @next = 0
      @closed = false
    end

    def open
      @closed = false
    end

    def close
      @closed = true
    end

    def closed?
      @closed
    end

    def create(name, tags)
      @lock.synchronize do
        @next += 1
        @items[@next] = Item.new(id: @next, name: name, tags: tags.dup)
      end
    end

    def get(id)
      @lock.synchronize { @items[id] }
    end

    def list(limit, offset)
      @lock.synchronize { @items.keys.sort.drop(offset).first(limit).map { |id| @items[id] } }
    end
  end
end
