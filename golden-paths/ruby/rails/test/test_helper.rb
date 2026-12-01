# frozen_string_literal: true

ENV["RAILS_ENV"] ||= "test"
ENV["GOLDEN_TEST_ROUTES"] = "1"

require_relative "../config/environment"
require_relative "support/golden_contract"
require "minitest/autorun"

# The app the shared harness and the integration tier drive.
GOLDEN_APP = -> { Rails.application }
