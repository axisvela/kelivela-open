# Conformance

Status: draft fixtures, 2026-12-02. There is no runner or certified service.

`fixtures/client-scenarios.json` describes provider-neutral behavior that any
client and compatible service must agree on. It is intentionally small and does
not prove isolation, TLS, multi-tenancy, crash recovery, or live-provider
behavior.

## Scenario Rules

- A scenario is deterministic and uses only the public contract.
- Each step names one operation and the expected result or stable error code.
- A service must reject unsupported mandatory capabilities rather than ignoring
  them.
- Reusing an idempotency key for another sandbox or request must conflict.
- A sandbox with commands unavailable must not execute a submitted command.
- `outcome_unknown` is not treated as success, cancellation, or cleanup.

Fault scenarios that require process crashes, network loss, provider failures,
or durable re-open are not represented as client-only scenarios. They belong in
the service test suite and must record the actual backend and environment.
