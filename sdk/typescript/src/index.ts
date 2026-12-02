export const PROTOCOL_VERSION = "0.1.0";

export interface Controls {
  network: string;
  isolation: string;
}

export interface Limits {
  maxFileBytes?: number;
  maxOutputBytes?: number;
  commandTimeoutMs?: number;
}

export interface Sandbox {
  id: string;
  state: string;
  revision: number;
  templateId: string;
  templateVersion: string;
  createdAt: string;
  expiresAt?: string;
  closedAt?: string;
  capabilities: string[];
  limits: Limits;
  controls?: Controls;
}

export interface FileEntry {
  path: string;
  name: string;
  isDir: boolean;
  size: number;
  version?: string;
}

export interface Operation {
  id: string;
  sandboxId: string;
  kind: string;
  state: string;
  revision: number;
  stopEvidence?: string;
  exitCode?: number;
  stdout: string;
  stderr: string;
  truncated?: boolean;
  error?: APIError;
  createdAt: string;
  updatedAt: string;
}

export interface Info {
  protocolVersion: string;
  capabilities: string[];
}

export interface CreateSandboxRequest {
  templateId: string;
  templateVersion: string;
  ttlSeconds: number;
  capabilities?: string[];
  requirements: Controls;
}

export interface SubmitOperationRequest {
  kind: string;
  argv: string[];
  dir?: string;
  timeoutMs?: number;
  maxOutputBytes?: number;
}

export class APIError extends Error {
  readonly status: number;
  readonly code: string;
  readonly requestId: string;
  readonly operationId: string;

  constructor(
    status: number,
    code: string,
    message: string,
    options: { requestId?: string; operationId?: string } = {}
  ) {
    super(`kelivela: ${code}: ${message}`);
    this.name = "APIError";
    this.status = status;
    this.code = code;
    this.requestId = options.requestId ?? "";
    this.operationId = options.operationId ?? "";
  }
}

const TERMINAL = new Set(["succeeded", "failed", "canceled", "outcome_unknown"]);
const READY = new Set(["ready", "closed", "failed", "cleanup_unknown"]);
const CLOSED = new Set(["closed", "failed", "cleanup_unknown"]);

export class Client {
  private readonly base: string;
  private readonly token: string;
  private readonly timeoutMs: number;

  constructor(baseUrl: string, token: string, timeoutMs = 10_000) {
    if (!baseUrl) throw new Error("baseUrl is required");
    if (!token) throw new Error("token is required");
    this.base = baseUrl.replace(/\/+$/, "") + "/sandbox/v1";
    this.token = token;
    this.timeoutMs = timeoutMs;
  }

  async info(): Promise<Info> {
    const payload = await this.request<Record<string, unknown>>("GET", "/info");
    return {
      protocolVersion: str(payload.protocolVersion),
      capabilities: strings(payload.capabilities),
    };
  }

  async createSandbox(
    idempotencyKey: string,
    request: CreateSandboxRequest
  ): Promise<Sandbox> {
    requireKey(idempotencyKey);
    return sandbox(await this.request("POST", "/sandboxes", {
      body: request,
      key: idempotencyKey,
    }));
  }

  async getSandbox(id: string): Promise<Sandbox> {
    return sandbox(await this.request("GET", `/sandboxes/${quote(id)}`));
  }

  async attachSandbox(id: string): Promise<Sandbox> {
    return sandbox(await this.request("POST", `/sandboxes/${quote(id)}/attach`));
  }

  async closeSandbox(id: string, idempotencyKey: string): Promise<Sandbox> {
    requireKey(idempotencyKey);
    return sandbox(await this.request("POST", `/sandboxes/${quote(id)}/close`, {
      key: idempotencyKey,
    }));
  }

  async waitSandbox(id: string, timeoutMs: number, pollMs = 50): Promise<Sandbox> {
    return this.waitSandboxState(id, READY, timeoutMs, pollMs);
  }

  async waitSandboxClosed(
    id: string,
    timeoutMs: number,
    pollMs = 50
  ): Promise<Sandbox> {
    return this.waitSandboxState(id, CLOSED, timeoutMs, pollMs);
  }

  private async waitSandboxState(
    id: string,
    states: Set<string>,
    timeoutMs: number,
    pollMs: number
  ): Promise<Sandbox> {
    const deadline = Date.now() + timeoutMs;
    for (;;) {
      const current = await this.getSandbox(id);
      if (states.has(current.state)) return current;
      if (Date.now() >= deadline) {
        throw new APIError(504, "DEADLINE_EXCEEDED", `sandbox ${id} remained ${current.state}`);
      }
      await sleep(pollMs);
    }
  }

  async writeFile(
    id: string,
    path: string,
    data: Uint8Array,
    expectedVersion = ""
  ): Promise<FileEntry> {
    const body: Record<string, unknown> = {
      contentBase64: Buffer.from(data).toString("base64"),
    };
    if (expectedVersion) body.expectedVersion = expectedVersion;
    return entry(await this.request("PUT", `/sandboxes/${quote(id)}/files`, {
      query: { path },
      body,
    }));
  }

  async readFile(
    id: string,
    path: string
  ): Promise<{ data: Buffer; entry: FileEntry }> {
    const payload = await this.request<Record<string, unknown>>(
      "GET",
      `/sandboxes/${quote(id)}/files`,
      { query: { path } }
    );
    return {
      data: Buffer.from(str(payload.contentBase64), "base64"),
      entry: entry(payload),
    };
  }

  async listEntries(id: string, path = ""): Promise<FileEntry[]> {
    const payload = await this.request<Record<string, unknown>>(
      "GET",
      `/sandboxes/${quote(id)}/entries`,
      { query: { path } }
    );
    return Array.isArray(payload.entries) ? payload.entries.map(entry) : [];
  }

  async deleteFile(id: string, path: string, recursive = false): Promise<void> {
    const query: Record<string, string> = { path };
    if (recursive) query.recursive = "true";
    await this.request("DELETE", `/sandboxes/${quote(id)}/files`, { query });
  }

  async submitOperation(
    id: string,
    idempotencyKey: string,
    request: SubmitOperationRequest
  ): Promise<Operation> {
    requireKey(idempotencyKey);
    return operation(await this.request("POST", `/sandboxes/${quote(id)}/operations`, {
      body: request,
      key: idempotencyKey,
    }));
  }

  async getOperation(id: string): Promise<Operation> {
    return operation(await this.request("GET", `/operations/${quote(id)}`));
  }

  async cancelOperation(id: string, idempotencyKey: string): Promise<Operation> {
    requireKey(idempotencyKey);
    return operation(await this.request("POST", `/operations/${quote(id)}/cancel`, {
      key: idempotencyKey,
    }));
  }

  async waitOperation(id: string, timeoutMs: number, pollMs = 50): Promise<Operation> {
    const deadline = Date.now() + timeoutMs;
    for (;;) {
      const current = await this.getOperation(id);
      if (TERMINAL.has(current.state)) return current;
      if (Date.now() >= deadline) {
        throw new APIError(
          504,
          "DEADLINE_EXCEEDED",
          `operation ${id} remained ${current.state}`,
          { operationId: id }
        );
      }
      await sleep(pollMs);
    }
  }

  private async request<T = Record<string, unknown>>(
    method: string,
    path: string,
    options: {
      query?: Record<string, string>;
      body?: unknown;
      key?: string;
    } = {}
  ): Promise<T> {
    let url = this.base + path;
    if (options.query) {
      const query = new URLSearchParams(options.query).toString();
      if (query) url += "?" + query;
    }
    const headers: Record<string, string> = {
      Authorization: "Bearer " + this.token,
    };
    let body: string | undefined;
    if (options.body !== undefined) {
      body = JSON.stringify(options.body);
      headers["Content-Type"] = "application/json";
    }
    if (options.key) headers["Idempotency-Key"] = options.key;
    let response: Response;
    try {
      response = await fetch(url, {
        method,
        headers,
        body,
        redirect: "error",
        signal: AbortSignal.timeout(this.timeoutMs),
      });
    } catch (error) {
      throw new APIError(503, "UNAVAILABLE", errorMessage(error));
    }
    const text = await response.text();
    if (!response.ok) throw httpError(response.status, text);
    if (!text) return {} as T;
    try {
      return JSON.parse(text) as T;
    } catch {
      throw new APIError(502, "UNAVAILABLE", "invalid JSON response");
    }
  }
}

function httpError(status: number, text: string): APIError {
  try {
    const payload = JSON.parse(text) as {
      error?: {
        code?: string;
        message?: string;
        requestId?: string;
        operationId?: string;
      };
    };
    if (payload.error?.code) {
      return new APIError(status, payload.error.code, payload.error.message ?? "", {
        requestId: payload.error.requestId,
        operationId: payload.error.operationId,
      });
    }
  } catch {
    void text;
  }
  return new APIError(status, "UNAVAILABLE", `unexpected status ${status}`);
}

function sandbox(value: Record<string, unknown>): Sandbox {
  const limits = isRecord(value.limits) ? value.limits : {};
  const controls = isRecord(value.controls)
    ? { network: str(value.controls.network), isolation: str(value.controls.isolation) }
    : undefined;
  return {
    id: str(value.id),
    state: str(value.state),
    revision: number(value.revision),
    templateId: str(value.templateId),
    templateVersion: str(value.templateVersion),
    createdAt: str(value.createdAt),
    ...(typeof value.expiresAt === "string" ? { expiresAt: value.expiresAt } : {}),
    ...(typeof value.closedAt === "string" ? { closedAt: value.closedAt } : {}),
    capabilities: strings(value.capabilities),
    limits: {
      maxFileBytes: number(limits.maxFileBytes),
      maxOutputBytes: number(limits.maxOutputBytes),
      commandTimeoutMs: number(limits.commandTimeoutMs),
    },
    ...(controls ? { controls } : {}),
  };
}

function operation(value: Record<string, unknown>): Operation {
  const error = isRecord(value.error)
    ? new APIError(
        number(value.error.status),
        str(value.error.code),
        str(value.error.message),
        {
          requestId: str(value.error.requestId),
          operationId: str(value.error.operationId),
        }
      )
    : undefined;
  return {
    id: str(value.id),
    sandboxId: str(value.sandboxId),
    kind: str(value.kind),
    state: str(value.state),
    revision: number(value.revision),
    ...(typeof value.stopEvidence === "string"
      ? { stopEvidence: value.stopEvidence }
      : {}),
    ...(typeof value.exitCode === "number" ? { exitCode: value.exitCode } : {}),
    stdout: str(value.stdout),
    stderr: str(value.stderr),
    ...(typeof value.truncated === "boolean" ? { truncated: value.truncated } : {}),
    ...(error ? { error } : {}),
    createdAt: str(value.createdAt),
    updatedAt: str(value.updatedAt),
  };
}

function entry(value: Record<string, unknown>): FileEntry {
  return {
    path: str(value.path),
    name: str(value.name),
    isDir: Boolean(value.isDir),
    size: number(value.size),
    ...(typeof value.version === "string" ? { version: value.version } : {}),
  };
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function str(value: unknown): string {
  return typeof value === "string" ? value : "";
}

function strings(value: unknown): string[] {
  return Array.isArray(value) ? value.filter((item): item is string => typeof item === "string") : [];
}

function number(value: unknown): number {
  return typeof value === "number" ? value : 0;
}

function requireKey(key: string): void {
  if (!key) throw new Error("idempotencyKey is required");
}

function quote(value: string): string {
  return encodeURIComponent(value);
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function errorMessage(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}
