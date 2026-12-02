-- C7's default store: in memory, alive as long as the nginx worker (the config runs ONE worker, so one store). B268.
local M = {}
M.__index = M

function M.new() return setmetatable({items = {}, closed = false}, M) end
function M:open() self.closed = false; return true end
function M:close() self.closed = true; return true end

function M:create(name, tags)
  local item = {id = #self.items + 1, name = name, tags = tags}
  self.items[#self.items + 1] = item
  return item
end

function M:get(id) return self.items[id] end

function M:list(limit, offset)
  local page = {}
  for i = offset + 1, math.min(offset + limit, #self.items) do page[#page + 1] = self.items[i] end
  return page
end

return M
