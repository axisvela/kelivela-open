local M = {}
local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

function M.encode(data)
  local out = {}
  for i = 1, #data, 3 do
    local a, b, c = data:byte(i, i + 2)
    b = b or 0
    c = c or 0
    local n = a * 65536 + b * 256 + c
    out[#out + 1] = alphabet:sub(math.floor(n / 262144) % 64 + 1, math.floor(n / 262144) % 64 + 1)
    out[#out + 1] = alphabet:sub(math.floor(n / 4096) % 64 + 1, math.floor(n / 4096) % 64 + 1)
    out[#out + 1] = i + 1 <= #data and alphabet:sub(math.floor(n / 64) % 64 + 1, math.floor(n / 64) % 64 + 1) or "="
    out[#out + 1] = i + 2 <= #data and alphabet:sub(n % 64 + 1, n % 64 + 1) or "="
  end
  return table.concat(out)
end

function M.decode(text)
  local values = {}
  for i = 1, #text do
    local index = alphabet:find(text:sub(i, i), 1, true)
    if not index then break end
    values[#values + 1] = index - 1
  end
  local out = {}
  for i = 1, #values, 4 do
    local a, b, c, d = values[i], values[i + 1], values[i + 2], values[i + 3]
    out[#out + 1] = string.char(a * 4 + math.floor(b / 16))
    if c then out[#out + 1] = string.char((b % 16) * 16 + math.floor(c / 4)) end
    if d then out[#out + 1] = string.char((c % 4) * 64 + d) end
  end
  return table.concat(out)
end

return M
