-- C6: configuration read and VALIDATED once, at startup, so a bad value stops the service before it serves. B268.
local M = {}

M.DEFAULT_GREETING = "hello, weyland"
M.EMPTY_GREETING = "GOLDEN_GREETING must not be empty"

function M.from_env(env)
  local greeting = env.GOLDEN_GREETING or M.DEFAULT_GREETING
  if greeting:match("^%s*$") then error(M.EMPTY_GREETING, 0) end
  return {greeting = greeting}
end

return M
