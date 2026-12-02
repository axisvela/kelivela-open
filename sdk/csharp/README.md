# KELIVELA C# SDK

.NET 8 client for the draft `/sandbox/v1` protocol.

```csharp
using Kelivela;

var client = new Client("http://127.0.0.1:18080", token);
var sandbox = await client.CreateSandboxAsync("run-123", new CreateSandboxRequest
{
    TemplateId = "reference",
    TemplateVersion = "1",
    TtlSeconds = 60,
    Capabilities = new[] { "files.read", "files.write", "commands.execute" },
    Requirements = new Controls { Network = "deny", Isolation = "none" },
});
sandbox = await client.WaitSandboxAsync(sandbox.Id, TimeSpan.FromSeconds(10));
await client.WriteFileAsync(sandbox.Id, "note.txt", "hello"u8.ToArray());
var operation = await client.SubmitOperationAsync(sandbox.Id, "echo",
    new SubmitOperationRequest { Kind = "command", Argv = new[] { "echo", "hello" } });
await client.WaitOperationAsync(operation.Id, TimeSpan.FromSeconds(10));
await client.CloseSandboxAsync(sandbox.Id, "close-123");
```

Errors are thrown as `APIException` with HTTP status, code, request ID, and
optional operation ID. The SDK performs no provider selection and does not
prove isolation.

## Test

```sh
dotnet run --project sdk/csharp/Kelivela.Open.Tests
```
