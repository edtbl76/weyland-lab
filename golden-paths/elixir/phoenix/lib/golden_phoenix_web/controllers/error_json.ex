defmodule GoldenPhoenixWeb.ErrorJSON do
  @moduledoc """
  C3 (B267): what reaches the endpoint's render_errors (no route, any exception) leaves as the one envelope. A 500's
  detail goes to the log, never to the client.
  """
  alias Golden.{ApiError, RequestPlug}

  def render("404.json", %{conn: conn}) do
    envelope(ApiError.not_found("no route for #{conn.method} #{conn.request_path}"), conn)
  end

  def render(template, %{conn: conn} = assigns) do
    if Map.has_key?(assigns, :reason) do
      Golden.Runtime.log(Golden.Runtime.current(), Golden.Http.error_line(RequestPlug.request_id(conn), assigns.reason))
    end

    status = template |> String.split(".") |> hd() |> String.to_integer()
    error = if status >= 500, do: ApiError.internal(), else: %ApiError{status: status, code: "error", message: "error"}
    envelope(error, conn)
  end

  defp envelope(error, conn), do: Jason.decode!(Golden.Http.envelope(error, RequestPlug.request_id(conn)))
end
