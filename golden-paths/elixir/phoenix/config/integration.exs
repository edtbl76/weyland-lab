import Config

# MIX_ENV=integration (B267): the integration tier (integration/, the integration-elixir CI step) runs against real
# backends with the same test endpoint settings: no server of its own, warnings only in the log.
config :golden_phoenix, GoldenPhoenixWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4003],
  secret_key_base: "4lNIxiTz3GU2Qz+Xrgt4czFojy1tl0o5ezR9JRx4G5E0I5/wm+tlJfgFaiCfMgIb",
  server: false

config :logger, level: :warning
config :phoenix, :plug_init_mode, :runtime
