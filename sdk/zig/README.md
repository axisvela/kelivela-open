# KELIVELA Zig SDK

Zig client for the draft `/sandbox/v1` protocol. The client uses `std.http` and
`std.json`, and accepts an injectable transport for offline tests.

```zig
var client = try kelivela.Client.init(allocator, "http://127.0.0.1:18080", token);
const info = try client.info();
const sandbox = try client.createSandbox("run-123", request);
_ = try client.writeFile(sandbox.object.get("id").?.string, "note.txt", "hello");
```

The SDK performs no provider selection and does not prove isolation.

## Test

```sh
zig test kelivela.zig
```
