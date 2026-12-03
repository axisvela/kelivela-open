# KELIVELA Octave SDK

Octave/MATLAB-compatible client for the draft `/sandbox/v1` protocol.

```matlab
client = kelivela_client("http://127.0.0.1:18080", token);
sandbox = kelivela_create_sandbox(client, "run-123", struct( ...
  "templateId", "reference", "templateVersion", "1", "ttlSeconds", 60, ...
  "capabilities", {{"files.read", "files.write", "commands.execute"}}, ...
  "requirements", struct("network", "deny", "isolation", "none")));
sandbox = kelivela_wait_sandbox(client, sandbox.id, 10, false);
kelivela_write_file(client, sandbox.id, "note.txt", "hello");
operation = kelivela_wait_operation(client, ...
  kelivela_submit_operation(client, sandbox.id, "echo", ...
    struct("kind", "command", "argv", {{"echo", "ok"}})).id, 10);
kelivela_close_sandbox(client, sandbox.id, "close-123");
```

Errors are raised as Octave errors prefixed with `kelivela:`. The SDK performs no
provider selection and does not prove isolation.

## Test

```sh
octave-cli --no-gui --quiet --eval "test_client"
```
