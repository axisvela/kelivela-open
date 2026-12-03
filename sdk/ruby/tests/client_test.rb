require_relative "../lib/kelivela"

files = {}
ready = false
closed = false
transport = lambda do |method, url, headers, body|
  path = URI.parse(url).path
  query = URI.parse(url).query.to_s
  target = URI.decode_www_form(query).to_h["path"].to_s
  send = lambda do |status, payload|
    [status, payload.nil? ? "" : JSON.generate(payload)]
  end
  next send.call(200, { "protocolVersion" => "0.1.0" }) if path == "/sandbox/v1/info"
  next send.call(401, { "error" => { "code" => "UNAUTHENTICATED" } }) unless headers["Authorization"] == "Bearer token"
  if path == "/sandbox/v1/sandboxes"
    ready = false
    next send.call(202, { "id" => "sbx-1", "state" => "creating" })
  end
  if path == "/sandbox/v1/sandboxes/sbx-1"
    if !ready
      ready = true
      next send.call(200, { "id" => "sbx-1", "state" => "ready" })
    end
    next send.call(200, { "id" => "sbx-1", "state" => closed ? "closed" : "ready" })
  end
  if path.end_with?("/close")
    closed = true
    next send.call(202, { "id" => "sbx-1", "state" => "closed" })
  end
  if path.end_with?("/files")
    if method == "PUT"
      files[target] = Base64.strict_decode64(JSON.parse(body)["contentBase64"])
      next send.call(200, { "path" => target, "name" => target, "size" => files[target].bytesize })
    end
    if method == "DELETE"
      files.delete(target)
      next send.call(204, nil)
    end
    next send.call(404, { "error" => { "code" => "NOT_FOUND" } }) unless files[target]
    next send.call(200, { "path" => target, "name" => target,
      "contentBase64" => Base64.strict_encode64(files[target]) })
  end
  if path.end_with?("/entries")
    next send.call(200, { "entries" => files.keys.map { |name| { "path" => name, "name" => name } } })
  end
  next send.call(202, { "id" => "op-1", "sandboxId" => "sbx-1", "kind" => "command", "state" => "queued" }) if path.end_with?("/operations")
  next send.call(200, { "id" => "op-1", "sandboxId" => "sbx-1", "kind" => "command",
    "state" => "succeeded", "exitCode" => 0 }) if path.start_with?("/sandbox/v1/operations/")
  send.call(404, { "error" => { "code" => "NOT_FOUND" } })
end

client = Kelivela::Client.new("http://127.0.0.1:18080", "token", transport: transport)
raise "info" unless client.info["protocolVersion"] == "0.1.0"
sandbox = client.create_sandbox("create", {
  "templateId" => "reference", "templateVersion" => "1", "ttlSeconds" => 60,
  "capabilities" => ["files.read", "files.write", "commands.execute"],
  "requirements" => { "network" => "deny", "isolation" => "none" },
})
sandbox = client.wait_sandbox(sandbox["id"], 2)
client.write_file(sandbox["id"], "note.txt", "hello")
raise "read" unless client.read_file(sandbox["id"], "note.txt")[0] == "hello"
operation = client.wait_operation(
  client.submit_operation(sandbox["id"], "echo", { "kind" => "command", "argv" => ["echo", "ok"] })["id"], 2)
raise "operation" unless operation["exitCode"] == 0
client.delete_file(sandbox["id"], "note.txt")
begin
  client.read_file(sandbox["id"], "note.txt")
  raise "expected missing"
rescue Kelivela::APIError => error
  raise "code" unless error.code == "NOT_FOUND"
end
client.close_sandbox(sandbox["id"], "close")
raise "closed" unless client.wait_sandbox_closed(sandbox["id"], 2)["state"] == "closed"
puts "Ruby SDK self-test passed"
