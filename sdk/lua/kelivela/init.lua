local json = require("kelivela.json")
local http = require("kelivela.http")

local M = {}
M.protocol_version = "0.1.0"

local function encode(value) return json.encode(value) end
local function decode(text) return json.parse(text) end

local function request(self, method, path, body, key)
  local headers = { { "Authorization", "Bearer " .. self.token } }
  if key and key ~= "" then
    headers[#headers + 1] = { "Idempotency-Key", key }
  end
  local payload = nil
  if body ~= nil then
    headers[#headers + 1] = { "Content-Type", "application/json" }
    payload = encode(body)
  end
  local text, ok, status = self.transport({
    url = self.base .. path,
    method = method,
    headers = headers,
    body = payload,
    capture_status = true,
  })
  if not ok or not status or status < 200 or status >= 300 then
    local detail = decode(text or "{}")
    local err = detail.error or {}
    error("kelivela: " .. (err.code or "UNAVAILABLE") .. ": " .. (err.message or "unexpected status"))
  end
  if text == nil or text:match("^%s*$") then return {} end
  return decode(text)
end

function M.new(base_url, token, transport)
  assert(base_url and base_url ~= "", "baseUrl is required")
  assert(token and token ~= "", "token is required")
  return setmetatable({
    base = base_url:gsub("/+$", "") .. "/sandbox/v1",
    token = token,
    transport = transport or http.request,
  }, { __index = M })
end

function M:info() return request(self, "GET", "/info") end

function M:create_sandbox(key, body)
  assert(key and key ~= "", "idempotencyKey is required")
  return request(self, "POST", "/sandboxes", body, key)
end

function M:get_sandbox(id) return request(self, "GET", "/sandboxes/" .. id) end
function M:attach_sandbox(id) return request(self, "POST", "/sandboxes/" .. id .. "/attach") end

function M:close_sandbox(id, key)
  assert(key and key ~= "", "idempotencyKey is required")
  return request(self, "POST", "/sandboxes/" .. id .. "/close", nil, key)
end

function M:wait_sandbox(id, timeout, closed)
  local deadline = os.time() + timeout
  while true do
    local value = self:get_sandbox(id)
    local states = closed and { closed = true, failed = true, cleanup_unknown = true }
      or { ready = true, closed = true, failed = true, cleanup_unknown = true }
    if states[value.state] then return value end
    if os.time() >= deadline then error("kelivela: DEADLINE_EXCEEDED: sandbox " .. id) end
    os.execute("sleep 0.05")
  end
end

function M:write_file(id, path, data)
  return request(self, "PUT", "/sandboxes/" .. id .. "/files?path=" .. path,
    { contentBase64 = require("kelivela.base64").encode(data) })
end

function M:read_file(id, path)
  local value = request(self, "GET", "/sandboxes/" .. id .. "/files?path=" .. path)
  return require("kelivela.base64").decode(value.contentBase64 or ""), value
end

function M:list_entries(id, path)
  local value = request(self, "GET", "/sandboxes/" .. id .. "/entries?path=" .. (path or ""))
  return value.entries or {}
end

function M:delete_file(id, path, recursive)
  local suffix = recursive and "&recursive=true" or ""
  request(self, "DELETE", "/sandboxes/" .. id .. "/files?path=" .. path .. suffix)
end

function M:submit_operation(id, key, body)
  assert(key and key ~= "", "idempotencyKey is required")
  return request(self, "POST", "/sandboxes/" .. id .. "/operations", body, key)
end

function M:wait_operation(id, timeout)
  local deadline = os.time() + timeout
  while true do
    local value = request(self, "GET", "/operations/" .. id)
    if value.state == "succeeded" or value.state == "failed"
      or value.state == "canceled" or value.state == "outcome_unknown" then
      return value
    end
    if os.time() >= deadline then error("kelivela: DEADLINE_EXCEEDED: operation " .. id) end
    os.execute("sleep 0.05")
  end
end

return M
