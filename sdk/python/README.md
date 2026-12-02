# KELIVELA Python SDK

Standard-library Python client for the draft `/sandbox/v1` protocol.

```python
from kelivela import Client, CreateSandboxRequest

client = Client("http://127.0.0.1:18080", token)
sandbox = client.create_sandbox("run-123", CreateSandboxRequest(
    template_id="reference",
    template_version="1",
    ttl_seconds=60,
    capabilities=["files.read", "files.write", "commands.execute"],
))
sandbox = client.wait_sandbox(sandbox.id, 10)
client.write_file(sandbox.id, "note.txt", b"hello")
operation = client.submit_operation(sandbox.id, "echo", {
    "kind": "command",
    "argv": ["echo", "hello"],
})
operation = client.wait_operation(operation.id, 10)
client.close_sandbox(sandbox.id, "close-123")
```

The SDK performs no provider selection and does not prove isolation. Errors are
raised as `APIError` with the HTTP status, stable code, request ID, and optional
operation ID.

## Test

```sh
python -m unittest discover -s tests -v
```
