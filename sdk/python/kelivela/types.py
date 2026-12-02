from __future__ import annotations

from dataclasses import dataclass, field
from typing import Optional


class APIError(Exception):
    def __init__(
        self,
        status: int,
        code: str,
        message: str,
        *,
        request_id: str = "",
        operation_id: str = "",
    ) -> None:
        super().__init__(f"kelivela: {code}: {message}")
        self.status = status
        self.code = code
        self.message = message
        self.request_id = request_id
        self.operation_id = operation_id


@dataclass(frozen=True)
class Controls:
    network: str = "deny"
    isolation: str = "none"


@dataclass(frozen=True)
class Limits:
    max_file_bytes: int = 0
    max_output_bytes: int = 0
    command_timeout_ms: int = 0


@dataclass(frozen=True)
class Sandbox:
    id: str
    state: str
    revision: int = 0
    template_id: str = ""
    template_version: str = ""
    created_at: str = ""
    expires_at: Optional[str] = None
    closed_at: Optional[str] = None
    capabilities: tuple[str, ...] = ()
    limits: Limits = field(default_factory=Limits)
    controls: Optional[Controls] = None


@dataclass(frozen=True)
class FileEntry:
    path: str
    name: str
    is_dir: bool = False
    size: int = 0
    version: str = ""


@dataclass(frozen=True)
class FileContent:
    path: str
    name: str
    size: int = 0
    version: str = ""
    content_base64: str = ""


@dataclass(frozen=True)
class Operation:
    id: str
    sandbox_id: str
    kind: str
    state: str
    revision: int = 0
    stop_evidence: str = ""
    exit_code: Optional[int] = None
    stdout: str = ""
    stderr: str = ""
    truncated: bool = False
    error: Optional[APIError] = None
    created_at: str = ""
    updated_at: str = ""

    @property
    def terminal(self) -> bool:
        return self.state in {"succeeded", "failed", "canceled", "outcome_unknown"}


@dataclass(frozen=True)
class Info:
    protocol_version: str
    capabilities: tuple[str, ...] = ()


__all__ = [
    "APIError",
    "Controls",
    "FileContent",
    "FileEntry",
    "Info",
    "Limits",
    "Operation",
    "Sandbox",
]
