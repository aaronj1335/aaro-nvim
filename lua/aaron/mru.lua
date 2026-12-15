local M = {}

-- The `items` named in `recent` (by `key(item)`, else the item itself), in
-- `recent`'s order, and the rest in their own order. Linear: no sorting.
function M.partition(items, recent, key)
  local rank = {}
  for i, k in ipairs(recent) do
    rank[k] = rank[k] or i
  end
  local slots, rest = {}, {}
  for _, item in ipairs(items) do
    local r = rank[key and key(item) or item]
    if r and slots[r] == nil then
      slots[r] = item
    else
      rest[#rest + 1] = item
    end
  end
  local front = {}
  for i = 1, #recent do
    if slots[i] ~= nil then
      front[#front + 1] = slots[i]
    end
  end
  return front, rest
end

function M.touch(recent, k, max)
  local out = { k }
  for _, r in ipairs(recent) do
    if r ~= k and #out < max then
      out[#out + 1] = r
    end
  end
  return out
end

return M
