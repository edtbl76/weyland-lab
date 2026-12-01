# frozen_string_literal: true

# B266: SimpleCov first, before any app code loads (it counts only what loads after it). coverage/.last_run.json is the
# coverage ratchet's figure (scripts/coverage-ratchet.sh). The integration tier and the Puma subprocesses are not
# counted: this is the unit lane's number.
require "simplecov"
SimpleCov.start do
  add_filter %r{\A/?(test|integration|smoke|config)/}
end

ENV["RAILS_ENV"] ||= "test"
ENV["GOLDEN_TEST_ROUTES"] = "1"

require_relative "../config/environment"
require_relative "support/golden_contract"
require "minitest/autorun"

# The app the shared harness and the integration tier drive.
GOLDEN_APP = -> { Rails.application }
