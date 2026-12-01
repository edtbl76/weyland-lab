defmodule GoldenPhoenixWeb.ItemController do
  @moduledoc "C1 + C2 + C7 (B267): the items, from the injected store; a rule broken is {:error, %ApiError{}}."
  use GoldenPhoenixWeb, :controller
  alias Golden.{ApiError, Http, ItemStore, Runtime}

  action_fallback(GoldenPhoenixWeb.FallbackController)

  def index(conn, params) do
    with {:ok, {limit, offset}} <- attempt(fn -> page_params(params) end) do
      json(conn, Http.page(ItemStore.list(Runtime.current().store, limit, offset), limit, offset))
    end
  end

  def show(conn, %{"id" => raw}) do
    with {:ok, id} <- attempt(fn -> Http.item_id(raw) end) do
      case ItemStore.get(Runtime.current().store, id) do
        nil -> {:error, ApiError.not_found("item #{id} not found")}
        item -> json(conn, item)
      end
    end
  end

  def create(conn, _params) do
    with {:ok, body} <- attempt(fn -> Golden.JsonBody.object!(conn) end),
         {:ok, input} <- GoldenPhoenix.ItemInput.validate(body) do
      conn |> put_status(201) |> json(ItemStore.create(Runtime.current().store, input.name, input.tags))
    end
  end

  defp page_params(params) do
    {Http.int_param("limit", params["limit"], 20, 1, 100), Http.int_param("offset", params["offset"], 0, 0, 2_147_483_647)}
  end

  # The shared rules raise an ApiError; an action returns it to the FallbackController instead.
  defp attempt(fun) do
    {:ok, fun.()}
  rescue
    error in ApiError -> {:error, error}
  end
end
