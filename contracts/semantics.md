# Draft Protocol Semantics

Status: draft, protocol `0.1.0`. This document supplements the OpenAPI schemas;
neither schema validation nor these rules certify a running service. Draft
revisions can break compatibility and must record their changes before SDKs ship.

## Identity And Admission

The authenticator binds a trusted tenant and subject. Request data and resource
IDs never establish that identity. Each read, mutation and idempotent replay is
authorized against current ownership and action permissions before returning data.
Non-owned resources return `NOT_FOUND`; an owned resource lacking an action or
granted capability returns `PERMISSION_DENIED`. Authentication failure is 401.

Service capabilities in `/info` describe implemented API features, not a grant
or a claim about every provider. Sandbox capabilities are the admitted subset.
`files.versioned_write` requires `files.read` and `files.write`;
`operations.cancel` requires `commands.execute`. Unsupported requested features
fail before a provider action. Lifecycle permissions are server policy, not
capabilities callers may grant themselves during creation.

Templates use immutable `(templateId, templateVersion)` pairs; no `latest` alias.
The service records their resolved configuration digest before creation. A
version must never be rebound to different content. Requirements are mandatory:
`network=deny` must actually be enforced; `allow` remains subject to server
policy. A specified isolation kind must match, except `none` requests no minimum
isolation guarantee. Tests may use non-isolating providers only with an explicitly
test-only template. Production admission may require stronger isolation regardless
of the caller's requirements. Returned controls describe what the backend
actually enforces; they are not an independent security attestation.

## Idempotency

The unique tuple is `(tenant, subject, action, Idempotency-Key)`. The target is
part of the canonical request digest, NOT part of this unique tuple. Therefore
the same key/action/identity on another sandbox conflicts; different subjects
can use the same key independently without probing each other's records.

The digest binds the target, normalized request, immutable template version and
effective requirements. Preserve argv order and empty arguments; sort set-like
capabilities and resolve omitted defaults before hashing. An existing intent is
looked up before re-resolving mutable server defaults. Its original admitted
defaults remain authoritative; never rebind an accepted intent on replay.

Persist the intent, resource and dispatch claim in ONE local transaction before
acknowledgement or external dispatch. A concurrent identical request receives the
same resource, never a second dispatch. A different digest returns `CONFLICT`.
Replay returns the current authorized resource snapshot, not stale cached data.

Creation and submission responses include a relative `Location` pointing to
their resource; clients resolve it only against the configured trusted origin.
Clients choose and retain a key before sending. After ambiguous delivery, query
or retry only the SAME key and request; never switch keys or providers.

Retain result snapshots for at least 24 hours after the last state change and
while an outcome is unresolved. Keys and deduplication tombstones are NOT pruned
in this draft. A tombstone rejects replay when no snapshot is retained. Future
pruning requires a reviewed, enforceable replay horizon, not just deleting rows
after a TTL. SDKs must not silently retry after switching credentials or identity.

## Sandbox Lifecycle

Create returns 202 and `creating` after durable admission, not after readiness.
An authorized replay returns 200 with the current state. Query until `ready`,
`failed` or `cleanup_unknown`, with a bounded local wait. Provisioning has a
server deadline independent of TTL. TTL begins at first ready; `expiresAt` is
then fixed and no renewal API is defined in this draft.

`ready` requires effective controls and expiry. Expiry atomically blocks new
file/command effects and schedules stop/cleanup; `expired` is NOT release
confirmation. Close atomically blocks new effects and arbitrates against submit
and dispatch. Ordinary close returns `CONFLICT` while any operation is unresolved.
No side effect may start after the closing admission wins that arbitration.

Close returns 202 with `closing` or `cleanup_unknown`, or 200 ONLY for confirmed
`closed`. `closedAt` requires backend destruction evidence. A failed create with
no known resource is `failed` only after confirmed absence; ambiguous creation or
destruction is `cleanup_unknown`, with `OUTCOME_UNKNOWN`. Query by the service
ID even if the provider ID was lost. A reconciler resolves uncertainty using
stable creation tokens; it must not infer destruction merely from a timeout.

`attach` is a ready-resource authorization check, not sharing, discovery by a
raw provider ID, a new session, a lease, or an authorization grant. It cannot
extend expiry or confer destroy rights. No public force-destroy API is included;
operator reconciliation and leak reporting remain service responsibilities.

## Operation State And Evidence

| State | Meaning | Allowed next states |
| --- | --- | --- |
| queued | Admitted, not dispatched | running, canceled, failed |
| running | Dispatch claimed; may be executing | succeeded, failed, cancel_requested, outcome_unknown |
| cancel_requested | Stop requested, not proven | canceled, succeeded, failed, outcome_unknown |
| outcome_unknown | May still execute; no safe replay | succeeded, failed, canceled after reconciliation |
| succeeded | Confirmed process exit, code 0 | None |
| failed | Confirmed nonzero exit, or known failure with no remaining execution | None |
| canceled | Confirmed never started or stopped without an accepted natural result | None |

Revision starts at 1 and increases on every committed observable change.
Conditional updates reject stale worker observations. Confirmed results cannot
be overwritten by a late cancel response. If natural completion evidence is
available before cancellation resolves, use its succeeded/failed result.

Queued cancel and worker claim arbitrate in the same transaction. Cancellation
before dispatch uses `stopEvidence=not_started` and makes zero provider calls.
`process_exit` means a process/descendant boundary documented by the adapter;
an exited shell is insufficient if descendants may still run. `provider_confirmed`
and `sandbox_destroyed` require corresponding backend evidence. The internal
record retains provenance, handle/token, observation time and provider version.

Nonzero process exit uses failed plus `EXECUTION_FAILED`. Local deadline expiry
or HTTP disconnection alone never establishes failed/canceled; unconfirmed stop
uses `outcome_unknown`. A deadline with confirmed stop may use failed with
`DEADLINE_EXCEEDED` and stop evidence. Terminal results require evidence even
when no exit code exists. Safe cleanup checks actual unresolved execution, not
a generic client-wait terminal predicate.

## Files And Limits

Decode URL parameters once. Reject NUL, backslash, drive/absolute paths and any
`..` component before backend access. Empty directory path is the root; empty
file path is invalid. Enforce backend containment including symlink/race cases;
schema patterns and string normalization do not prove filesystem containment.

Bound encoded HTTP request and JSON response bodies at 8 MiB before unbounded
allocation. A full listing whose encoded representation exceeds this budget
fails with RESOURCE_EXHAUSTED, even below 1000 entries. Do not truncate JSON or
return an apparently complete partial list. The decoded/output budgets below
are separate from this transport bound.

This draft bounds decoded files at 4 MiB, list results at 1000 direct entries,
and combined stdout/stderr at 1 MiB. A lower Sandbox limit wins. Above-limit
requests are rejected, never silently clamped. Directory overflow returns
`RESOURCE_EXHAUSTED`, not a partial listing. No pagination or streaming yet.

Base64 must decode strictly; schemas' contentEncoding is an annotation, not a
runtime decoder. Validate decoded size too. Output is UTF-8 with invalid bytes
replaced before applying the aggregate UTF-8 byte budget; set truncated when
discarding output. JSON escaping is not counted as process output bytes. Do not
split a UTF-8 character when truncating. Bytes cannot be modeled by maxLength alone.

Only argv[0] must be nonempty; other arguments may be empty. Never join argv into
an implicit shell command. Exceeding a Sandbox timeout/output limit fails admission.
Omitted command limits resolve to that Sandbox's limits before idempotency hashing.

Version tokens are opaque and optional without `files.versioned_write`. If that
capability is granted, reads and successful writes return a nonempty version.
expectedVersion requires atomic backend compare-and-replace: unsupported returns
`CAPABILITY_UNSUPPORTED`; mismatch returns `CONFLICT`, both with zero mutation.
Ambiguous write/delete errors include sandboxId; no automatic mutation retry is
promised. This draft has no file-write idempotency or transaction guarantee.

## HTTP Errors

| Code | HTTP | Meaning |
| --- | --- | --- |
| INVALID_ARGUMENT | 400 | Malformed or invalid request |
| UNAUTHENTICATED | 401 | Missing/invalid authentication |
| PERMISSION_DENIED | 403 | Owned target, action not permitted |
| NOT_FOUND | 404 | Missing or non-owned target |
| CONFLICT | 409 | State, idempotency or version conflict |
| CAPABILITY_UNSUPPORTED | 422 | Required feature/control cannot be supplied |
| RESOURCE_EXHAUSTED | 413 or 429 | Payload/result size or quota/concurrency limit |
| UNAVAILABLE | 503 | No confirmed accepted effect; query/retry only by original key if applicable |
| DEADLINE_EXCEEDED | 504 | Request wait exceeded; not stop evidence |
| OUTCOME_UNKNOWN | 503 | External effect cannot be determined; never blindly repeat |
| EXECUTION_FAILED | Not a transport error | Nonzero command result in a 200 Operation query |

All errors carry requestId. Ambiguous resource effects include any already
allocated sandboxId/operationId. Cancellation/close errors never imply cleanup.
