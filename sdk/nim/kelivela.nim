import std/[base64, httpclient, json, os, strutils, times, uri]

const protocolVersion* = "0.1.0"

type
  KelivelaError* = object of CatchableError
    status*: int
    code*: string

  Transport* = proc(httpMethod, url: string, headers: seq[(string, string)],
    body: string): (int, string) {.closure.}

  Client* = object
    base*: string
    token*: string
    transport*: Transport

proc defaultTransport(httpMethod, url: string, headers: seq[(string, string)],
    body: string): (int, string) =
  var client = newHttpClient(timeout = 30_000)
  var requestHeaders = newHttpHeaders()
  for (name, value) in headers:
    requestHeaders[name] = value
  let response = client.request(url, httpMethod = httpMethod, headers = requestHeaders,
    body = body)
  result = (response.code.int, response.body)

proc newClient*(baseUrl, token: string, transport: Transport = nil): Client =
  if baseUrl.len == 0 or token.len == 0:
    raise newException(ValueError, "baseUrl and token are required")
  Client(base: baseUrl.strip(chars = {'/'}, trailing = true) & "/sandbox/v1",
    token: token, transport: if transport.isNil: defaultTransport else: transport)

proc request(client: Client, httpMethod, path: string, body: JsonNode = nil,
    key = ""): JsonNode =
  var headers = @[("Authorization", "Bearer " & client.token)]
  if key.len > 0:
    headers.add(("Idempotency-Key", key))
  var payload = ""
  if body != nil:
    headers.add(("Content-Type", "application/json"))
    payload = $body
  let (status, text) = client.transport(httpMethod, client.base & path, headers, payload)
  if status < 200 or status >= 300:
    var code = "UNAVAILABLE"
    var message = "unexpected status " & $status
    try:
      let detail = parseJson(text)
      code = detail["error"]["code"].getStr(code)
      message = detail["error"]["message"].getStr(message)
    except CatchableError:
      discard
    var error = newException(KelivelaError, "kelivela: " & code & ": " & message)
    error.status = status
    error.code = code
    raise error
  if text.strip.len == 0:
    return newJObject()
  result = parseJson(text)

proc info*(client: Client): JsonNode = client.request("GET", "/info")

proc createSandbox*(client: Client, key: string, body: JsonNode): JsonNode =
  if key.len == 0: raise newException(ValueError, "idempotencyKey is required")
  client.request("POST", "/sandboxes", body, key)

proc getSandbox*(client: Client, id: string): JsonNode =
  client.request("GET", "/sandboxes/" & encodeUrl(id))

proc attachSandbox*(client: Client, id: string): JsonNode =
  client.request("POST", "/sandboxes/" & encodeUrl(id) & "/attach")

proc closeSandbox*(client: Client, id, key: string): JsonNode =
  if key.len == 0: raise newException(ValueError, "idempotencyKey is required")
  client.request("POST", "/sandboxes/" & encodeUrl(id) & "/close", key = key)

proc waitSandbox*(client: Client, id: string, timeoutMs: int, closed = false): JsonNode =
  let deadline = epochTime() * 1000 + timeoutMs.float
  while true:
    result = client.getSandbox(id)
    let state = result["state"].getStr
    let states = if closed: @["closed", "failed", "cleanup_unknown"]
                 else: @["ready", "closed", "failed", "cleanup_unknown"]
    if state in states: return
    if epochTime() * 1000 >= deadline:
      raise newException(KelivelaError, "kelivela: DEADLINE_EXCEEDED: sandbox " & id & " remained " & state)
    sleep(50)

proc waitSandboxClosed*(client: Client, id: string, timeoutMs: int): JsonNode =
  client.waitSandbox(id, timeoutMs, true)

proc writeFile*(client: Client, id, path: string, data: string): JsonNode =
  client.request("PUT", "/sandboxes/" & encodeUrl(id) & "/files?path=" & encodeUrl(path),
    %*{"contentBase64": base64.encode(data)})

proc readFile*(client: Client, id, path: string): (string, JsonNode) =
  let value = client.request("GET", "/sandboxes/" & encodeUrl(id) & "/files?path=" & encodeUrl(path))
  (base64.decode(value["contentBase64"].getStr), value)

proc listEntries*(client: Client, id: string, path = ""): seq[JsonNode] =
  let value = client.request("GET", "/sandboxes/" & encodeUrl(id) & "/entries?path=" & encodeUrl(path))
  for item in value["entries"]:
    result.add(item)

proc deleteFile*(client: Client, id, path: string, recursive = false) =
  let suffix = if recursive: "&recursive=true" else: ""
  discard client.request("DELETE", "/sandboxes/" & encodeUrl(id) & "/files?path=" & encodeUrl(path) & suffix)

proc submitOperation*(client: Client, id, key: string, body: JsonNode): JsonNode =
  if key.len == 0: raise newException(ValueError, "idempotencyKey is required")
  client.request("POST", "/sandboxes/" & encodeUrl(id) & "/operations", body, key)

proc waitOperation*(client: Client, id: string, timeoutMs: int): JsonNode =
  let deadline = epochTime() * 1000 + timeoutMs.float
  while true:
    result = client.request("GET", "/operations/" & encodeUrl(id))
    let state = result["state"].getStr
    if state in ["succeeded", "failed", "canceled", "outcome_unknown"]: return
    if epochTime() * 1000 >= deadline:
      raise newException(KelivelaError, "kelivela: DEADLINE_EXCEEDED: operation " & id & " remained " & state)
    sleep(50)
