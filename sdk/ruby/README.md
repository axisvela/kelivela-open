# KELIVELA Ruby SDK

Ruby 3.1+ client for the draft `/sandbox/v1` protocol.

```ruby
require "kelivela"

client = Kelivela::Client.new("http://127.0.0.1:18080", token)
sandbox = client.create_sandbox("run-123", {
  "templateId" => "reference", "templateVersion" => "1", "ttlSeconds" => 60,
  "capabilities" => ["files.read", "files.write", "commands.execute"],
  "requirements" => { "network" => "deny", "isolation" => "none" },
})
sandbox = client.wait_sandbox(sandbox["id"], 10)
client.write_file(sandbox["id"], "note.txt", "hello")
operation = client.wait_operation(
  client.submit_operation(sandbox["id"], "echo",
    { "kind" => "command", "argv" => ["echo", "hello"] })["id"], 10)
client.close_sandbox(sandbox["id"], "close-123")
```

Errors are raised as `Kelivela::APIError` with HTTP status, code, request ID, and
optional operation ID. The SDK performs no provider selection and does not
prove isolation.

## Test

```sh
ruby tests/client_test.rb
```
