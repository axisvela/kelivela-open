from __future__ import annotations

import base64
import json
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from typing import Any, Optional

from .types import (
    APIError,
    Controls,
    FileContent,
    FileEntry,
    Info,
    Limits,
    Operation,
    Sandbox,
)

_API = "/sandbox/v1"
_REDIRECT_CODES = {301, 302, 303, 307, 308}


@dataclass(frozen=True)
class CreateSandboxRequest:
    template_id: str
    template_version: str
    ttl_seconds: int
    capabilities: tuple[str, ...] = ()
    requirements: Controls = Controls()

    def payload(self) -> dict[str, Any]:
        return {
            "templateId": self.template_id,
            "templateVersion": self.template_version,
            "ttlSeconds": self.ttl_seconds,
            "capabilities": list(self.capabilities),
            "requirements": {
                "network": self.requirements.network,
                "isolation": self.requirements.isolation,
            },
        }


@dataclass(frozen=True)
class SubmitOperationRequest:
    kind: str
    argv: tuple[str, ...]
    dir: str = ""
    timeout_ms: int = 0
    max_output_bytes: int = 0

    def payload(self) -> dict[str, Any]:
        payload = {"kind": self.kind, "argv": list(self.argv)}
        if self.dir:
            payload["dir"] = self.dir
        if self.timeout_ms:
            payload["timeoutMs"] = self.timeout_ms
        if self.max_output_bytes:
            payload["maxOutputBytes"] = self.max_output_bytes
        return payload


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class Client:
    def __init__(
        self,
        base_url: str,
        token: str,
        timeout: float = 10.0,
        opener: Optional[urllib.request.OpenerDirector] = None,
    ) -> None:
        if not base_url:
            raise ValueError("base_url is required")
        if not token:
            raise ValueError("token is required")
        self._base = base_url.rstrip("/") + _API
        self._token = token
        self._timeout = timeout
        self._opener = opener or urllib.request.build_opener(_NoRedirect())

    def info(self) -> Info:
        payload = self._request("GET", "/info")
        return Info(
            protocol_version=payload.get("protocolVersion", ""),
            capabilities=tuple(payload.get("capabilities") or ()),
        )

    def create_sandbox(
        self, idempotency_key: str, request: CreateSandboxRequest
    ) -> Sandbox:
        if not idempotency_key:
            raise ValueError("idempotency_key is required")
        return _sandbox(self._request(
            "POST", "/sandboxes", body=request.payload(), key=idempotency_key
        ))

    def get_sandbox(self, sandbox_id: str) -> Sandbox:
        return _sandbox(self._request("GET", f"/sandboxes/{_quote(sandbox_id)}"))

    def attach_sandbox(self, sandbox_id: str) -> Sandbox:
        return _sandbox(self._request(
            "POST", f"/sandboxes/{_quote(sandbox_id)}/attach"
        ))

    def close_sandbox(self, sandbox_id: str, idempotency_key: str) -> Sandbox:
        if not idempotency_key:
            raise ValueError("idempotency_key is required")
        return _sandbox(self._request(
            "POST",
            f"/sandboxes/{_quote(sandbox_id)}/close",
            key=idempotency_key,
        ))

    def wait_sandbox(
        self, sandbox_id: str, timeout: float, poll_interval: float = 0.05
    ) -> Sandbox:
        deadline = time.monotonic() + timeout
        current: Optional[Sandbox] = None
        while True:
            current = self.get_sandbox(sandbox_id)
            if current.state in {"ready", "closed", "failed", "cleanup_unknown"}:
                return current
            if time.monotonic() >= deadline:
                raise APIError(
                    504,
                    "DEADLINE_EXCEEDED",
                    f"sandbox {sandbox_id} remained {current.state}",
                )
            time.sleep(poll_interval)

    def wait_sandbox_closed(
        self, sandbox_id: str, timeout: float, poll_interval: float = 0.05
    ) -> Sandbox:
        deadline = time.monotonic() + timeout
        current: Optional[Sandbox] = None
        while True:
            current = self.get_sandbox(sandbox_id)
            if current.state in {"closed", "failed", "cleanup_unknown"}:
                return current
            if time.monotonic() >= deadline:
                raise APIError(
                    504,
                    "DEADLINE_EXCEEDED",
                    f"sandbox {sandbox_id} remained {current.state}",
                )
            time.sleep(poll_interval)

    def write_file(
        self,
        sandbox_id: str,
        path: str,
        data: bytes,
        expected_version: str = "",
    ) -> FileEntry:
        body: dict[str, Any] = {
            "contentBase64": base64.b64encode(data).decode("ascii")
        }
        if expected_version:
            body["expectedVersion"] = expected_version
        return _entry(self._request(
            "PUT",
            f"/sandboxes/{_quote(sandbox_id)}/files",
            query={"path": path},
            body=body,
        ))

    def read_file(
        self, sandbox_id: str, path: str
    ) -> tuple[bytes, FileEntry]:
        payload = self._request(
            "GET",
            f"/sandboxes/{_quote(sandbox_id)}/files",
            query={"path": path},
        )
        content = FileContent(
            path=payload.get("path", ""),
            name=payload.get("name", ""),
            size=int(payload.get("size", 0)),
            version=payload.get("version", ""),
            content_base64=payload.get("contentBase64", ""),
        )
        try:
            data = base64.b64decode(content.content_base64, validate=True)
        except ValueError as error:
            raise APIError(502, "UNAVAILABLE", "invalid file payload") from error
        return data, FileEntry(
            path=content.path,
            name=content.name,
            size=content.size,
            version=content.version,
        )

    def list_entries(self, sandbox_id: str, path: str = "") -> list[FileEntry]:
        payload = self._request(
            "GET",
            f"/sandboxes/{_quote(sandbox_id)}/entries",
            query={"path": path},
        )
        return [_entry(item) for item in payload.get("entries") or ()]

    def delete_file(
        self, sandbox_id: str, path: str, recursive: bool = False
    ) -> None:
        query = {"path": path}
        if recursive:
            query["recursive"] = "true"
        self._request(
            "DELETE", f"/sandboxes/{_quote(sandbox_id)}/files", query=query
        )

    def submit_operation(
        self,
        sandbox_id: str,
        idempotency_key: str,
        request: SubmitOperationRequest,
    ) -> Operation:
        if not idempotency_key:
            raise ValueError("idempotency_key is required")
        return _operation(self._request(
            "POST",
            f"/sandboxes/{_quote(sandbox_id)}/operations",
            body=request.payload(),
            key=idempotency_key,
        ))

    def get_operation(self, operation_id: str) -> Operation:
        return _operation(self._request("GET", f"/operations/{_quote(operation_id)}"))

    def cancel_operation(
        self, operation_id: str, idempotency_key: str
    ) -> Operation:
        if not idempotency_key:
            raise ValueError("idempotency_key is required")
        return _operation(self._request(
            "POST",
            f"/operations/{_quote(operation_id)}/cancel",
            key=idempotency_key,
        ))

    def wait_operation(
        self, operation_id: str, timeout: float, poll_interval: float = 0.05
    ) -> Operation:
        deadline = time.monotonic() + timeout
        current: Optional[Operation] = None
        while True:
            current = self.get_operation(operation_id)
            if current.terminal:
                return current
            if time.monotonic() >= deadline:
                raise APIError(
                    504,
                    "DEADLINE_EXCEEDED",
                    f"operation {operation_id} remained {current.state}",
                    operation_id=operation_id,
                )
            time.sleep(poll_interval)

    def _request(
        self,
        method: str,
        path: str,
        *,
        query: Optional[dict[str, str]] = None,
        body: Optional[dict[str, Any]] = None,
        key: str = "",
    ) -> dict[str, Any]:
        url = self._base + path
        if query is not None:
            url += "?" + urllib.parse.urlencode(query)
        data = None if body is None else json.dumps(body).encode("utf-8")
        request = urllib.request.Request(url, data=data, method=method)
        request.add_header("Authorization", "Bearer " + self._token)
        if key:
            request.add_header("Idempotency-Key", key)
        if data is not None:
            request.add_header("Content-Type", "application/json")
        try:
            with self._opener.open(request, timeout=self._timeout) as response:
                if response.status in _REDIRECT_CODES:
                    raise APIError(
                        response.status, "UNAVAILABLE", "unexpected redirect"
                    )
                payload = response.read()
        except urllib.error.HTTPError as error:
            raise _http_error(error) from None
        except OSError as error:
            raise APIError(503, "UNAVAILABLE", str(error)) from None
        if not payload:
            return {}
        try:
            decoded = json.loads(payload.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as error:
            raise APIError(502, "UNAVAILABLE", "invalid JSON response") from error
        if not isinstance(decoded, dict):
            raise APIError(502, "UNAVAILABLE", "response is not a JSON object")
        return decoded


def wait_sandbox(
    client: Client, sandbox_id: str, timeout: float, poll_interval: float = 0.05
) -> Sandbox:
    return client.wait_sandbox(sandbox_id, timeout, poll_interval)


def wait_sandbox_closed(
    client: Client, sandbox_id: str, timeout: float, poll_interval: float = 0.05
) -> Sandbox:
    return client.wait_sandbox_closed(sandbox_id, timeout, poll_interval)


def wait_operation(
    client: Client, operation_id: str, timeout: float, poll_interval: float = 0.05
) -> Operation:
    return client.wait_operation(operation_id, timeout, poll_interval)


def _quote(value: str) -> str:
    return urllib.parse.quote(value, safe="")


def _sandbox(payload: dict[str, Any]) -> Sandbox:
    limits = payload.get("limits") or {}
    controls = payload.get("controls")
    return Sandbox(
        id=str(payload.get("id", "")),
        state=payload.get("state", ""),
        revision=int(payload.get("revision", 0)),
        template_id=payload.get("templateId", ""),
        template_version=payload.get("templateVersion", ""),
        created_at=payload.get("createdAt", ""),
        expires_at=payload.get("expiresAt"),
        closed_at=payload.get("closedAt"),
        capabilities=tuple(payload.get("capabilities") or ()),
        limits=Limits(
            max_file_bytes=int(limits.get("maxFileBytes", 0)),
            max_output_bytes=int(limits.get("maxOutputBytes", 0)),
            command_timeout_ms=int(limits.get("commandTimeoutMs", 0)),
        ),
        controls=(
            Controls(
                network=controls.get("network", ""),
                isolation=controls.get("isolation", ""),
            )
            if isinstance(controls, dict)
            else None
        ),
    )


def _operation(payload: dict[str, Any]) -> Operation:
    error = payload.get("error")
    detail = None
    if isinstance(error, dict):
        detail = APIError(
            int(error.get("status", 0)),
            error.get("code", ""),
            error.get("message", ""),
            request_id=error.get("requestId", ""),
            operation_id=error.get("operationId", ""),
        )
    return Operation(
        id=str(payload.get("id", "")),
        sandbox_id=payload.get("sandboxId", ""),
        kind=payload.get("kind", ""),
        state=payload.get("state", ""),
        revision=int(payload.get("revision", 0)),
        stop_evidence=payload.get("stopEvidence", ""),
        exit_code=payload.get("exitCode"),
        stdout=payload.get("stdout", ""),
        stderr=payload.get("stderr", ""),
        truncated=bool(payload.get("truncated", False)),
        error=detail,
        created_at=payload.get("createdAt", ""),
        updated_at=payload.get("updatedAt", ""),
    )


def _entry(payload: dict[str, Any]) -> FileEntry:
    return FileEntry(
        path=payload.get("path", ""),
        name=payload.get("name", ""),
        is_dir=bool(payload.get("isDir", False)),
        size=int(payload.get("size", 0)),
        version=payload.get("version", ""),
    )


def _http_error(error: urllib.error.HTTPError) -> APIError:
    try:
        payload = json.loads(error.read().decode("utf-8"))
    except (OSError, ValueError):
        payload = None
    finally:
        error.close()
    if isinstance(payload, dict) and isinstance(payload.get("error"), dict):
        detail = payload["error"]
        return APIError(
            error.code,
            detail.get("code") or "UNAVAILABLE",
            detail.get("message", ""),
            request_id=detail.get("requestId", ""),
            operation_id=detail.get("operationId", ""),
        )
    return APIError(error.code, "UNAVAILABLE", f"unexpected status {error.code}")
