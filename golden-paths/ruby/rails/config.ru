# frozen_string_literal: true

# Rack entrypoint: Rails boots here (config/initializers/golden.rb builds Golden.runtime from the env).
require_relative "config/environment"

run Rails.application
