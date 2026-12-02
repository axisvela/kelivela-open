# KELIVELA TypeScript SDK

Node.js 20+ client for the draft `/sandbox/v1` protocol.

```ts
import { Client, CreateSandboxRequest } from "@axisvela/kelivela-open";

const client = new Client("http://127.0.0.1:18080", token);
const request: CreateSandboxRequest = {
  templateId: "reference",
  templateVersion: "1",
  ttlSeconds: 60,
  capabilities: ["files.read", "files.write", "commands.execute"],
  requirements: { network: "deny", isolation: "none" },
};
const sandbox = await client.waitSandbox(
  (await client.createSandbox("run-123", request)).id,
  10_000,
);
await client.writeFile(sandbox.id, "note.txt", Buffer.from("hello"));
const operation = await client.submitOperation(sandbox.id, "echo", {
  kind: "command",
  argv: ["echo", "hello"],
});
await client.waitOperation(operation.id, 10_000);
await client.closeSandbox(sandbox.id, "close-123");
```

Errors are thrown as `APIError` with the HTTP status, stable code, request ID,
and optional operation ID. The SDK performs no provider selection and does not
prove isolation.

## Test

```sh
npm install
npm test
```
