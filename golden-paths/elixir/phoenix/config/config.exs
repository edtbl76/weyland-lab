# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :golden_phoenix,
  generators: [timestamp_type: :utc_datetime]

# Configure the endpoint
# C8 (B267): on shutdown Bandit stops accepting and gives in-flight requests up to shutdown_timeout to finish.
config :golden_phoenix, GoldenPhoenixWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  http: [thousand_island_options: [shutdown_timeout: 20_000]],
  render_errors: [
    formats: [json: GoldenPhoenixWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: GoldenPhoenix.PubSub

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
