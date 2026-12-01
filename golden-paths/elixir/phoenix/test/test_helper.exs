# The deliberately-failing test carries @tag :selfcheck; a normal `mix test` excludes it here and the
# lane self-check runs ONLY it via `mix test --only selfcheck`. Tag-based → fail-closed on a rename.
# GOLDEN_TEST_ROUTES turns on the tests' routes (/boom, /slow) in the in-process app.
System.put_env("GOLDEN_TEST_ROUTES", "1")
ExUnit.start(exclude: [:selfcheck])
