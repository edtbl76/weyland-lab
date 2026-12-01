defmodule GoldenPhoenixWeb.Router do
  use GoldenPhoenixWeb, :router

  pipeline :api do
    plug(:accepts, ["json"])
  end

  # The contract lives at the root (not /api): /health /ready /hello /metrics, and C1's /items.
  scope "/", GoldenPhoenixWeb do
    pipe_through(:api)

    get("/health", GoldenController, :health)
    get("/ready", GoldenController, :ready)
    get("/hello", GoldenController, :hello)
    get("/metrics", GoldenController, :metrics)
    get("/items", ItemController, :index)
    get("/items/:id", ItemController, :show)
    post("/items", ItemController, :create)

    # The tests' routes (they answer 404 unless GOLDEN_TEST_ROUTES=1): an unhandled error and an in-flight request.
    get("/boom", GoldenController, :boom)
    get("/slow", GoldenController, :slow)
  end
end
