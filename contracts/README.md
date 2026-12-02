# KELIVELA Contract Draft

Status: draft for review, 2026-12-02. This is not a published stable contract.
No service implementation or language SDK is covered by this status.

The provider-neutral protocol is defined in
[`sandbox-v1.openapi.json`](sandbox-v1.openapi.json). The provisional namespace
is `/sandbox/v1`; the existing PRAXO-CORE `/workspace/v1` prototype is not
renamed or declared compatible by this contract.

[Protocol semantics](semantics.md) defines identity, idempotency, state
transitions, stop evidence, lifecycle, byte limits, and error mapping. It is
part of the draft; the OpenAPI file alone is not the complete behavioral contract.

## Rules

- Resource identifiers are opaque. Clients must not parse them or use a
  provider identifier as authorization.
- Every create, command, cancel, and close request carries an `Idempotency-Key`.
  Its unique scope is tenant/subject/action/key; target belongs in the digest.
  Another target conflicts within that scope; unrelated subjects are independent.
- Cancellation is not proof of stop. `outcome_unknown` is neither success nor
  a safe cleanup state.
- A timeout or disconnected HTTP request does not prove that a remote command
  stopped.
- Unsupported mandatory capabilities fail the request; they are not silently
  downgraded.
- File paths are POSIX-relative to the sandbox root. Absolute paths, traversal,
  and platform-specific separators are invalid.
- Outputs and files are tool data. Isolation does not make them trusted
  instructions, Skills, or business facts.
- Provider selection, credentials, templates, and limits are service-side
  concerns. Clients do not send provider credentials.

## Versioning

The protocol version is independent of service and SDK versions. Any change to
a field, enum, error, event, idempotency rule, or state meaning requires
compatibility review and updated conformance fixtures.

## Not Yet Stable

The following remain open until real backend verification and SDK consumption:

- live evidence for admitted controls, templates, expiry, and stop confirmation;
- provider support for stable-token reconciliation after response loss;
- actual service/SDK conformance, packaged consumers and operational acceptance.

Streaming, pagination, renewal, access leases, and public force-destroy are not
included. Attach is only an existing-access check. Draft changes replace the
earlier draft shapes without claiming backward compatibility with published SDKs;
no SDK is shipped. Product/protocol versions remain plain `0.1.0`; draft status
is metadata, not a release suffix.
