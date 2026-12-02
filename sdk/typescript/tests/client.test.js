const assert = require("node:assert/strict");
const http = require("node:http");
const test = require("node:test");
const { Client, APIError } = require("../dist");

const TOKEN = "test-token";

function serve() {
  const state = { sandboxes: new Map(), files: new Map(), operations: new Map(), keys: new Map(), seq: 0 };
  const server = http.createServer(async (req, res) => {
    const url = new URL(req.url, "http://localhost");
    const parts = url.pathname.split("/").filter(Boolean);
    const body = await readJSON(req);
    const send = (status, payload) => {
      const data = payload === undefined ? "" : JSON.stringify(payload);
      res.writeHead(status, data ? { "Content-Type": "application/json" } : {});
      res.end(data);
    };
    if (parts.join("/") === "sandbox/v1/info") {
      return send(200, { protocolVersion: "0.1.0", capabilities: ["files.read"] });
    }
    if (req.headers.authorization !== `Bearer ${TOKEN}`) {
      return send(401, { error: { code: "UNAUTHENTICATED", message: "missing token" } });
    }
    if (req.method === "POST" && parts.join("/") === "sandbox/v1/sandboxes") {
      const key = req.headers["idempotency-key"];
      if (state.keys.has("create:" + key)) return send(202, state.sandboxes.get(state.keys.get("create:" + key)));
      const id = `sbx-${++state.seq}`;
      const value = {
        id, state: "creating", revision: 1,
        templateId: body.templateId, templateVersion: body.templateVersion,
        capabilities: body.capabilities ?? [], limits: {},
        controls: body.requirements,
      };
      state.sandboxes.set(id, value);
      state.files.set(id, new Map());
      state.keys.set("create:" + key, id);
      return send(202, value);
    }
    if (parts[2] === "sandboxes" && parts[4] === "attach") {
      return send(200, state.sandboxes.get(parts[3]));
    }
    if (parts[2] === "sandboxes" && parts[4] === "close") {
      const value = state.sandboxes.get(parts[3]);
      value.state = "closed";
      value.revision++;
      return send(202, value);
    }
    if (parts[2] === "sandboxes" && parts.length === 4 && req.method === "GET") {
      const value = state.sandboxes.get(parts[3]);
      if (!value) return send(404, { error: { code: "NOT_FOUND", message: "missing" } });
      if (value.state === "creating") {
        value.state = "ready";
        value.revision++;
      }
      return send(200, value);
    }
    if (parts[2] === "sandboxes" && parts[4] === "files") {
      const files = state.files.get(parts[3]);
      const path = url.searchParams.get("path") ?? "";
      if (req.method === "PUT") {
        const data = Buffer.from(body.contentBase64 ?? "", "base64");
        files.set(path, data);
        return send(200, { path, name: path, isDir: false, size: data.length, version: "1" });
      }
      if (req.method === "GET") {
        const data = files.get(path);
        if (!data) return send(404, { error: { code: "NOT_FOUND", message: "missing" } });
        return send(200, {
          path, name: path, isDir: false, size: data.length, version: "1",
          contentBase64: data.toString("base64"),
        });
      }
      if (req.method === "DELETE") {
        files.delete(path);
        return send(204);
      }
    }
    if (parts[2] === "sandboxes" && parts[4] === "entries") {
      const files = state.files.get(parts[3]);
      const root = url.searchParams.get("path") ?? "";
      const entries = [...files.entries()]
        .filter(([path]) => path.startsWith(root))
        .map(([path, data]) => ({ path, name: path, isDir: false, size: data.length }));
      return send(200, { entries });
    }
    if (parts[2] === "sandboxes" && parts[4] === "operations") {
      const key = req.headers["idempotency-key"];
      const identity = JSON.stringify(body);
      if (state.keys.has("operation:" + key)) {
        if (state.keys.get("body:" + key) !== identity) {
          return send(409, { error: { code: "CONFLICT", message: "key reused" } });
        }
        return send(202, state.operations.get(state.keys.get("operation:" + key)));
      }
      const id = `op-${state.operations.size + 1}`;
      const value = { id, sandboxId: parts[3], kind: body.kind, state: "queued", revision: 1 };
      state.operations.set(id, value);
      state.keys.set("operation:" + key, id);
      state.keys.set("body:" + key, identity);
      return send(202, value);
    }
    if (parts[2] === "operations" && parts.length === 4) {
      const value = state.operations.get(parts[3]);
      if (value.state === "queued") {
        value.state = "succeeded";
        value.exitCode = 0;
        value.stdout = "ok";
      }
      return send(200, value);
    }
    if (parts[2] === "operations" && parts[4] === "cancel") {
      const value = state.operations.get(parts[3]);
      value.state = "canceled";
      return send(202, value);
    }
    send(404, { error: { code: "NOT_FOUND", message: "unknown route" } });
  });
  return new Promise((resolve) => {
    server.listen(0, "127.0.0.1", () => resolve(server));
  });
}

function readJSON(req) {
  return new Promise((resolve) => {
    let data = "";
    req.on("data", (chunk) => (data += chunk));
    req.on("end", () => {
      try {
        resolve(data ? JSON.parse(data) : {});
      } catch {
        resolve({});
      }
    });
  });
}

function request() {
  return {
    templateId: "reference",
    templateVersion: "1",
    ttlSeconds: 60,
    capabilities: ["files.read", "files.write", "commands.execute"],
    requirements: { network: "deny", isolation: "none" },
  };
}

test("lifecycle, files, and operations", async () => {
  const server = await serve();
  const { port } = server.address();
  const base = `http://127.0.0.1:${port}`;
  try {
    const client = new Client(base, TOKEN);
    const info = await client.info();
    assert.equal(info.protocolVersion, "0.1.0");
    const sandbox = await client.waitSandbox(
      (await client.createSandbox("create", request())).id, 2000
    );
    assert.equal(sandbox.state, "ready");
    assert.equal((await client.attachSandbox(sandbox.id)).id, sandbox.id);
    await client.writeFile(sandbox.id, "dir/a.txt", Buffer.from("hello"));
    const read = await client.readFile(sandbox.id, "dir/a.txt");
    assert.equal(read.data.toString(), "hello");
    assert.deepEqual((await client.listEntries(sandbox.id, "dir")).map((e) => e.path), ["dir/a.txt"]);
    await client.deleteFile(sandbox.id, "dir/a.txt");
    await assert.rejects(() => client.readFile(sandbox.id, "dir/a.txt"), (error) => {
      assert.ok(error instanceof APIError);
      assert.equal(error.code, "NOT_FOUND");
      return true;
    });
    const operation = await client.submitOperation(sandbox.id, "same", {
      kind: "command", argv: ["echo", "one"],
    });
    assert.equal((await client.submitOperation(sandbox.id, "same", {
      kind: "command", argv: ["echo", "one"],
    })).id, operation.id);
    await assert.rejects(() => client.submitOperation(sandbox.id, "same", {
      kind: "command", argv: ["echo", "other"],
    }), (error) => error.code === "CONFLICT");
    const result = await client.waitOperation(operation.id, 2000);
    assert.equal(result.state, "succeeded");
    assert.equal(result.exitCode, 0);
    assert.equal((await client.cancelOperation(operation.id, "cancel")).state, "canceled");
    await client.closeSandbox(sandbox.id, "close");
    assert.equal((await client.waitSandboxClosed(sandbox.id, 2000)).state, "closed");
  } finally {
    server.close();
  }
});

test("unauthorized errors keep status and code", async () => {
  const server = await serve();
  const { port } = server.address();
  try {
    const client = new Client(`http://127.0.0.1:${port}`, "wrong");
    await assert.rejects(() => client.getSandbox("missing"), (error) => {
      assert.equal(error.status, 401);
      assert.equal(error.code, "UNAUTHENTICATED");
      return true;
    });
  } finally {
    server.close();
  }
});
