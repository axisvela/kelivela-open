import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CONTRACT = ROOT / "contracts" / "sandbox-v1.openapi.json"
FIXTURES = ROOT / "conformance" / "fixtures" / "client-scenarios.json"
REQUIRED_PATHS = {
    "/sandbox/v1/info",
    "/sandbox/v1/sandboxes",
    "/sandbox/v1/sandboxes/{sandboxId}",
    "/sandbox/v1/sandboxes/{sandboxId}/attach",
    "/sandbox/v1/sandboxes/{sandboxId}/close",
    "/sandbox/v1/sandboxes/{sandboxId}/files",
    "/sandbox/v1/sandboxes/{sandboxId}/entries",
    "/sandbox/v1/sandboxes/{sandboxId}/operations",
    "/sandbox/v1/operations/{operationId}",
    "/sandbox/v1/operations/{operationId}/cancel",
}
REQUIRED_STATES = {
    "creating",
    "ready",
    "closing",
    "closed",
    "expired",
    "failed",
    "cleanup_unknown",
}
REQUIRED_OPERATION_STATES = {
    "queued",
    "running",
    "cancel_requested",
    "succeeded",
    "failed",
    "canceled",
    "outcome_unknown",
}
REQUIRED_ERRORS = {
    "INVALID_ARGUMENT",
    "UNAUTHENTICATED",
    "PERMISSION_DENIED",
    "NOT_FOUND",
    "CONFLICT",
    "CAPABILITY_UNSUPPORTED",
    "RESOURCE_EXHAUSTED",
    "UNAVAILABLE",
    "DEADLINE_EXCEEDED",
    "OUTCOME_UNKNOWN",
}


def resolve(pointer):
    if not pointer.startswith("#/"):
        return None
    value = json.loads(CONTRACT.read_text(encoding="utf-8"))
    for part in pointer[2:].split("/"):
        value = value[part.replace("~1", "/").replace("~0", "~")]
    return value


def walk_refs(value):
    if isinstance(value, dict):
        for key, item in value.items():
            if key == "$ref":
                yield item
            else:
                yield from walk_refs(item)
    elif isinstance(value, list):
        for item in value:
            yield from walk_refs(item)


def main() -> int:
    problems = []
    contract = json.loads(CONTRACT.read_text(encoding="utf-8"))
    fixtures = json.loads(FIXTURES.read_text(encoding="utf-8"))
    if contract.get("openapi") != "3.1.0":
        problems.append("contract must use OpenAPI 3.1.0")
    paths = set(contract.get("paths", {}))
    problems.extend(f"missing contract path: {path}" for path in sorted(REQUIRED_PATHS - paths))
    problems.extend(f"unexpected draft path: {path}" for path in sorted(paths - REQUIRED_PATHS))

    operation_ids = []
    for path, item in contract.get("paths", {}).items():
        for method, operation in item.items():
            if method == "parameters":
                continue
            operation_ids.append(operation.get("operationId", ""))
    if len(operation_ids) != len(set(operation_ids)):
        problems.append("operationId values are not unique")
    if any(not operation_id for operation_id in operation_ids):
        problems.append("every operation needs an operationId")

    for ref in walk_refs(contract):
        if not ref.startswith("#/"):
            problems.append(f"non-local reference is not allowed in the draft: {ref}")
            continue
        try:
            resolve(ref)
        except (KeyError, IndexError, TypeError):
            problems.append(f"unresolved reference: {ref}")

    schemas = contract.get("components", {}).get("schemas", {})
    states = set(schemas["SandboxState"]["enum"])
    operation_states = set(schemas["OperationState"]["enum"])
    errors = set(schemas["ErrorCode"]["enum"])
    problems.extend(f"missing sandbox state: {value}" for value in sorted(REQUIRED_STATES - states))
    problems.extend(f"missing operation state: {value}" for value in sorted(REQUIRED_OPERATION_STATES - operation_states))
    problems.extend(f"missing error code: {value}" for value in sorted(REQUIRED_ERRORS - errors))

    if fixtures.get("protocolVersion") != "0.1.0-draft":
        problems.append("fixture protocolVersion does not match the draft")
    seen = set()
    for scenario in fixtures.get("scenarios", []):
        scenario_id = scenario.get("id", "")
        if not scenario_id or scenario_id in seen:
            problems.append(f"scenario id missing or duplicated: {scenario_id!r}")
        seen.add(scenario_id)
        if not scenario.get("steps"):
            problems.append(f"scenario has no steps: {scenario_id}")
        for index, step in enumerate(scenario.get("steps", [])):
            if not step.get("op"):
                problems.append(f"{scenario_id} step {index} has no op")

    if problems:
        print("\n".join(problems))
        return 1
    print(f"contract checks ok: {len(paths)} paths, {len(seen)} scenarios")
    return 0


if __name__ == "__main__":
    sys.exit(main())
