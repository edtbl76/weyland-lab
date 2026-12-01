# GENERATED from golden-paths-shared/ruby/lib/golden/http.rb by scripts/sync-golden-shared.sh: edit the source, not this copy.
# frozen_string_literal: true

# The HTTP-side rules every Ruby path shares: the error envelope (C3), the request id and access-log line (C4), the
# query/id rules and the body's shape (C2). Each framework then validates the body's RULES in its own idiom
# (ActiveModel in Rails, dry-validation in Sinatra).
#
# SOURCE: golden-paths-shared/ruby/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
module Golden
  REQUEST_ID_HEADER = "X-Request-ID"
  REQUEST_ID_ENV = "golden.request_id"

  # An error the envelope carries as-is.
  class ApiError < StandardError
    attr_reader :status, :code, :fields

    def initialize(status, code, message, fields = [])
      super(message)
      @status = status
      @code = code
      @fields = fields
    end

    def self.invalid(*fields) = new(422, "validation_failed", "the request is invalid", fields)
    def self.not_found(message) = new(404, "not_found", message)
    def self.not_ready = new(503, "not_ready", "the service is starting")
    def self.method_not_allowed = new(405, "method_not_allowed", "method not allowed")
    def self.internal = new(500, "internal", "internal error")
    def self.malformed_json = invalid({ field: "body", message: "malformed JSON" })
  end

  # C3's one error shape: {"error": {code, message, request_id[, fields]}}.
  def self.envelope(error, request_id)
    body = { code: error.code, message: error.message, request_id: request_id }
    body[:fields] = error.fields unless error.fields.empty?
    { error: body }
  end

  # The id to use: the one sent, or a new 32-hex one.
  def self.request_id(sent)
    sent.nil? || sent.empty? ? SecureRandom.hex(16) : sent
  end

  # C4's JSON access-log line, in the order every ecosystem writes it.
  def self.access_line(method, path, status, request_id, seconds)
    "{\"method\":#{method.to_json},\"path\":#{path.to_json},\"status\":#{status}," \
      "\"request_id\":#{request_id.to_json},\"duration_ms\":#{(seconds * 1000).round(3)}}"
  end

  # The log line for an unhandled error (its detail never reaches the client).
  def self.error_line(request_id, error)
    { event: "unhandled_error", request_id: request_id, error: error.to_s }.to_json
  end

  # C2's rule for a query parameter: the default when absent, else an int in [lo, hi] or a 422 naming it.
  def self.int_param(name, raw, default, low, high)
    return default if raw.nil?
    raise ApiError.invalid({ field: name, message: "must be an integer" }) unless raw.match?(/\A-?\d+\z/)

    value = raw.to_i
    return value if value.between?(low, high)

    raise ApiError.invalid({ field: name, message: "must be between #{low} and #{high}" })
  end

  # C2's rule for the path id: a positive integer or a 422 naming it.
  def self.item_id(raw)
    return raw.to_i if raw.to_s.match?(/\A\d+\z/) && raw.to_i >= 1

    raise ApiError.invalid({ field: "id", message: "must be a positive integer" })
  end

  # C2: the decoded JSON body, or a 422 for a body that is not JSON at all.
  def self.json_body(raw)
    JSON.parse(raw.to_s)
  rescue JSON::ParserError
    raise ApiError.malformed_json
  end

  # GET /items' answer.
  def self.page(items, limit, offset)
    { items: items.map(&:to_h), limit: limit, offset: offset }
  end

  # A framework's route in the contract's form: Sinatra "GET /items/:id", Rails "/items/:id(.:format)" -> /items/{id}.
  def self.template(route)
    return "" if route.nil? || route.empty?

    route.sub(/\A[A-Z]+ /, "").sub("(.:format)", "").gsub(/:(\w+)/, '{\1}')
  end
end
