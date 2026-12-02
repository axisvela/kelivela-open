# Conformance

Status: draft fixtures, 2026-12-02. The format is specified, statically
validated, and exercised by the Python wire runner and the Go SDK runner against
the reference service in CI. No live provider is certified.

The Python runner validates exact HTTP success statuses and raw wire fields. The
Go runner exercises the published SDK API and validates states, error codes,
resource IDs, paths, content, and exit codes. Typed SDK success responses do not
expose the HTTP status code, so exact success-status coverage remains in the
Python runner.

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

Run the runner against a compatible service with:

```sh
python3 conformance/run.py --base-url http://127.0.0.1:18080 \
  --actor alice=alice-token --actor bob=bob-token

cd conformance/go
go run . --base-url http://127.0.0.1:18080 \
  --fixtures ../fixtures/client-scenarios.json \
  --actor alice=alice-token,bob=bob-token
```

Fault scenarios that require process crashes, network loss, provider failures,
or durable re-open are not represented as client-only scenarios. They belong in
the service test suite and must record the actual backend and environment.

## Execution Format

`scenario.schema.json` defines the format. The runner supplies credentials for
actor aliases; fixtures contain no tokens or identity authority. Each run must
use an isolated identity/key namespace: prefix keys with a fresh run/scenario ID,
but preserve intentionally repeated keys within that scenario. The `reference@1`
template is test-only and explicitly requests no isolation guarantee.

createSandbox and submitOperation may save the response id with saveAs.
sandbox/operation reference only earlier aliases of the correct resource type.
expect.sameAs compares the returned id with an earlier alias, not a whole mutable
snapshot. A response must validate against its OpenAPI response schema as well
as the expected status, error code and optional fields.

waitSandbox/waitOperation repeat the corresponding GET until expect.state is
observed. Respect timeoutMs and pollIntervalMs; do not resubmit a mutation while
waiting. Unexpected terminal states or deadline expiry fail the scenario. A
local wait failure is not a remote cancellation or stop confirmation.

Always attempt every finally step, even after a failure. ifBound skips only an
alias never successfully allocated, not a real cleanup error. Preserve any id
from an ambiguous error for reconciliation, and bind a declared saveAs to the
allocated resource ID from that error when available. Record cleanup failures alongside
the original failure; report residual resource IDs without secrets. Do not hide
unknown operations or force-close them just to make the test green.

Negative requests deliberately violate a request schema; the checker verifies
they are invalid and expect INVALID_ARGUMENT. This never permits a positive
request to omit required fields. A capability/authorization error is not schema
invalidity. HTTP rejection alone is not zero-effect proof; controlled-provider
effect counters and crash/stop tests remain service-side acceptance requirements.
