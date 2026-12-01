# frozen_string_literal: true

# C1: the routes. The catch-all last, so an unknown route (or a method a route does not take) is the 404 envelope.
Rails.application.routes.draw do
  get "/health",  to: "golden#health"
  get "/ready",   to: "golden#ready"
  get "/hello",   to: "golden#hello"
  get "/metrics", to: "golden#metrics"

  get  "/items",     to: "items#index"
  get  "/items/:id", to: "items#show"
  post "/items",     to: "items#create"

  if ENV["GOLDEN_TEST_ROUTES"] == "1" # the tests' routes: an unhandled error and an in-flight request
    get "/boom", to: "golden#boom"
    get "/slow", to: "golden#slow"
  end

  match "*path", to: "golden#not_found", via: :all
end
