# KELIVELA Elixir SDK

Elixir client for the draft `/sandbox/v1` protocol using `:httpc` and OTP JSON.

```elixir
client = KelivelaOpen.new("http://127.0.0.1:18080", token)
sandbox = KelivelaOpen.wait_sandbox(client,
  KelivelaOpen.create_sandbox(client, "run-123", %{
    "templateId" => "reference", "templateVersion" => "1",
    "ttlSeconds" => 60,
    "capabilities" => ["files.read", "files.write", "commands.execute"],
    "requirements" => %{"network" => "deny", "isolation" => "none"}
  })["id"], 10)
KelivelaOpen.write_file(client, sandbox["id"], "note.txt", "hello")
operation = KelivelaOpen.wait_operation(client,
  KelivelaOpen.submit_operation(client, sandbox["id"], "echo",
    %{"kind" => "command", "argv" => ["echo", "ok"]})["id"], 10)
KelivelaOpen.close_sandbox(client, sandbox["id"], "close-123")
```

The SDK performs no provider selection and does not prove isolation.

## Test

```sh
elixir test/client_test.exs
```
