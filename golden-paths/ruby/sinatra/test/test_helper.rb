# frozen_string_literal: true

ENV["RACK_ENV"] ||= "test"
ENV["GOLDEN_TEST_ROUTES"] = "1"

require_relative "../app"
require_relative "support/golden_contract"
require "minitest/autorun"

# The app the shared harness and the integration tier drive.
GOLDEN_APP = -> { GoldenApp }
