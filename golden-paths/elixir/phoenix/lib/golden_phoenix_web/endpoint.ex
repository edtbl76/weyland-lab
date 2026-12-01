defmodule GoldenPhoenixWeb.Endpoint do
  # API only (B267): no session, no static files. Golden.RequestPlug comes first (C4/C5/C11); Golden.JsonBody decodes
  # the body instead of Plug.Parsers, so a malformed body is the contract's 422, not Plug's 400 (C2).
  use Phoenix.Endpoint, otp_app: :golden_phoenix

  if code_reloading? do
    plug(Phoenix.CodeReloader)
  end

  plug(Golden.RequestPlug)
  plug(Golden.JsonBody)
  plug(Plug.Head)
  plug(GoldenPhoenixWeb.Router)
end
