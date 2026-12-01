# frozen_string_literal: true

# Golden-path self-test (Ruby / Rails): the minimal contract and deep contract v2 (C1-C8, C11), one test per row, from
# the shared harness (test/support/golden_contract.rb): in-process through the full Rails stack, and under Puma for
# real. C10 (OpenAPI) is skipped for Rails: no native document (docs/concepts/golden-path-capabilities.md).
require_relative "test_helper"

class ContractTest < Minitest::Test
  include Golden::ContractTests

  def golden_app = Rails.application
  def service_name = GoldenController::SERVICE_NAME
end

class ProcessTest < Minitest::Test
  include Golden::ProcessTests

  def service_name = GoldenController::SERVICE_NAME
end
