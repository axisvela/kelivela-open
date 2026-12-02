from __future__ import annotations

import base64
import json
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TOKEN = "test-token"


class State:
    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.sandboxes: dict[str, dict] = {}
        self.files: dict[str, dict[str, bytes]] = {}
        self.operations: dict[str, dict] = {}
        self.keys: dict[str, str] = {}


class Handler(BaseHTTPRequestHandler):
    server_version = "FakeKelivela/0.1"

    def log_message(self, format, *args):
        return

    @property
    def state(self) -> State:
        return self.server.state

    def do_GET(self):
        self._dispatch("GET")

    def do_POST(self):
        self._dispatch("POST")

    def do_PUT(self):
        self._dispatch("PUT")

    def do_DELETE(self):
        self._dispatch("DELETE")

    def _dispatch(self, method: str) -> None:
        parsed = urllib.parse.urlsplit(self.path)
        parts = parsed.path.strip("/").split("/")
        query = urllib.parse.parse_qs(parsed.query)
        if parts == ["sandbox", "v1", "info"] and method == "GET":
            return self._send(200, {
                "protocolVersion": "0.1.0",
                "capabilities": ["files.read", "commands.execute"],
            })
        if parts[:2] != ["sandbox", "v1"]:
            return self._error(404, "NOT_FOUND", "unknown route")
        if not self._authorized():
            return
        try:
            self._route(method, parts, query)
        except ValueError:
            self._error(400, "INVALID_ARGUMENT", "invalid request body")

    def _route(self, method: str, parts: list[str], query: dict) -> None:
        if method == "POST" and parts == ["sandbox", "v1", "sandboxes"]:
            return self._create()
        if len(parts) >= 4 and parts[2] == "sandboxes":
            sandbox_id = parts[3]
            if len(parts) == 4 and method == "GET":
                return self._get(sandbox_id)
            if len(parts) == 5:
                action = parts[4]
                if method == "POST" and action == "attach":
                    return self._attach(sandbox_id)
                if method == "POST" and action == "close":
                    return self._close(sandbox_id)
                if method == "POST" and action == "operations":
                    return self._submit(sandbox_id)
                if action == "files":
                    return self._files(method, sandbox_id, query)
                if action == "entries" and method == "GET":
                    return self._entries(sandbox_id, query)
        if len(parts) >= 4 and parts[2] == "operations":
            operation_id = parts[3]
            if len(parts) == 4 and method == "GET":
                return self._get_operation(operation_id)
            if len(parts) == 5 and parts[4] == "cancel" and method == "POST":
                return self._cancel(operation_id)
        self._error(404, "NOT_FOUND", "unknown route")

    def _create(self) -> None:
        body = self._json()
        key = self._key()
        if not key:
            return self._error(400, "INVALID_ARGUMENT", "idempotency key is required")
        with self.state.lock:
            existing = self.state.keys.get("create:" + key)
            if existing:
                return self._send(202, self.state.sandboxes[existing])
            sandbox_id = f"sbx-{len(self.state.sandboxes) + 1}"
            sandbox = {
                "id": sandbox_id,
                "state": "creating",
                "revision": 1,
                "templateId": body.get("templateId", ""),
                "templateVersion": body.get("templateVersion", ""),
                "capabilities": body.get("capabilities") or [],
                "limits": {
                    "maxFileBytes": 1 << 20,
                    "maxOutputBytes": 1 << 20,
                    "commandTimeoutMs": 30000,
                },
                "controls": body.get("requirements") or {},
            }
            self.state.sandboxes[sandbox_id] = sandbox
            self.state.files[sandbox_id] = {}
            self.state.keys["create:" + key] = sandbox_id
            return self._send(202, sandbox)

    def _get(self, sandbox_id: str) -> None:
        sandbox = self.state.sandboxes.get(sandbox_id)
        if not sandbox:
            return self._error(404, "NOT_FOUND", "sandbox not found")
        if sandbox["state"] == "creating":
            sandbox["state"] = "ready"
            sandbox["revision"] = 2
        self._send(200, sandbox)

    def _attach(self, sandbox_id: str) -> None:
        sandbox = self.state.sandboxes.get(sandbox_id)
        if not sandbox:
            return self._error(404, "NOT_FOUND", "sandbox not found")
        if sandbox["state"] != "ready":
            return self._error(409, "CONFLICT", f"sandbox is {sandbox['state']}")
        self._send(200, sandbox)

    def _close(self, sandbox_id: str) -> None:
        if not self._key():
            return self._error(400, "INVALID_ARGUMENT", "idempotency key is required")
        sandbox = self.state.sandboxes.get(sandbox_id)
        if not sandbox:
            return self._error(404, "NOT_FOUND", "sandbox not found")
        sandbox["state"] = "closed"
        sandbox["revision"] = int(sandbox.get("revision", 0)) + 1
        self._send(202, sandbox)

    def _files(self, method: str, sandbox_id: str, query: dict) -> None:
        files = self.state.files.get(sandbox_id)
        if files is None:
            return self._error(404, "NOT_FOUND", "sandbox not found")
        path = (query.get("path") or [""])[0]
        if method == "PUT":
            body = self._json()
            files[path] = base64.b64decode(body.get("contentBase64", ""))
            return self._send(200, {
                "path": path,
                "name": path.rsplit("/", 1)[-1],
                "size": len(files[path]),
                "version": "1",
            })
        if method == "GET":
            data = files.get(path)
            if data is None:
                return self._error(404, "NOT_FOUND", "file not found")
            return self._send(200, {
                "path": path,
                "name": path.rsplit("/", 1)[-1],
                "size": len(data),
                "version": "1",
                "contentBase64": base64.b64encode(data).decode("ascii"),
            })
        if method == "DELETE":
            recursive = (query.get("recursive") or [""])[0] == "true"
            if recursive:
                for name in list(files):
                    if name.startswith(path):
                        del files[name]
            elif path in files:
                del files[path]
            else:
                return self._error(404, "NOT_FOUND", "file not found")
            return self._send(204, None)
        self._error(405, "INVALID_ARGUMENT", "method not allowed")

    def _entries(self, sandbox_id: str, query: dict) -> None:
        files = self.state.files.get(sandbox_id)
        if files is None:
            return self._error(404, "NOT_FOUND", "sandbox not found")
        root = (query.get("path") or [""])[0]
        entries = [
            {
                "path": path,
                "name": path.rsplit("/", 1)[-1],
                "size": len(data),
                "isDir": False,
            }
            for path, data in files.items()
            if path.startswith(root)
        ]
        self._send(200, {"entries": entries})

    def _submit(self, sandbox_id: str) -> None:
        body = self._json()
        key = self._key()
        if not key:
            return self._error(400, "INVALID_ARGUMENT", "idempotency key is required")
        sandbox = self.state.sandboxes.get(sandbox_id)
        if not sandbox:
            return self._error(404, "NOT_FOUND", "sandbox not found")
        if "commands.execute" not in sandbox.get("capabilities", []):
            return self._error(403, "PERMISSION_DENIED", "command not allowed")
        identity = json.dumps(body, sort_keys=True)
        with self.state.lock:
            existing = self.state.keys.get("operation:" + key)
            if existing:
                if self.state.keys.get("operation-body:" + key) != identity:
                    return self._error(409, "CONFLICT", "key reused")
                return self._send(202, self.state.operations[existing])
            operation_id = f"op-{len(self.state.operations) + 1}"
            operation = {
                "id": operation_id,
                "sandboxId": sandbox_id,
                "kind": body.get("kind", ""),
                "state": "queued",
                "revision": 1,
            }
            self.state.operations[operation_id] = operation
            self.state.keys["operation:" + key] = operation_id
            self.state.keys["operation-body:" + key] = identity
            self._send(202, operation)

    def _get_operation(self, operation_id: str) -> None:
        operation = self.state.operations.get(operation_id)
        if not operation:
            return self._error(404, "NOT_FOUND", "operation not found")
        if operation["state"] == "queued":
            operation["state"] = "succeeded"
            operation["exitCode"] = 0
            operation["stdout"] = "ok"
            operation["revision"] = 2
        self._send(200, operation)

    def _cancel(self, operation_id: str) -> None:
        if not self._key():
            return self._error(400, "INVALID_ARGUMENT", "idempotency key is required")
        operation = self.state.operations.get(operation_id)
        if not operation:
            return self._error(404, "NOT_FOUND", "operation not found")
        operation["state"] = "canceled"
        operation["revision"] = int(operation.get("revision", 0)) + 1
        self._send(202, operation)

    def _authorized(self) -> bool:
        if self.headers.get("Authorization") != "Bearer " + TOKEN:
            self._error(401, "UNAUTHENTICATED", "missing token")
            return False
        return True

    def _key(self) -> str:
        return self.headers.get("Idempotency-Key", "")

    def _json(self) -> dict:
        length = int(self.headers.get("Content-Length", "0"))
        if length == 0:
            return {}
        return json.loads(self.rfile.read(length).decode("utf-8"))

    def _error(self, status: int, code: str, message: str) -> None:
        self._send(status, {"error": {"code": code, "message": message}})

    def _send(self, status: int, payload: dict | None) -> None:
        data = b"" if payload is None else json.dumps(payload).encode("utf-8")
        self.send_response(status)
        if data:
            self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if data:
            self.wfile.write(data)


def serve() -> ThreadingHTTPServer:
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    server.state = State()
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    return server
