import base64
import binascii
import json
import sys
from pathlib import Path

from jsonschema import Draft202012Validator, FormatChecker
from openapi_spec_validator import OpenAPIV31SpecValidator
from referencing import Registry, Resource
from referencing.jsonschema import DRAFT202012

ROOT = Path(__file__).resolve().parents[1]
CONTRACT = ROOT / "contracts" / "sandbox-v1.openapi.json"
FIXTURES = ROOT / "conformance" / "fixtures" / "client-scenarios.json"
URN = "urn:kelivela:contract"
HTTP_ERRORS = {
    "INVALID_ARGUMENT": {400}, "UNAUTHENTICATED": {401},
    "PERMISSION_DENIED": {403}, "NOT_FOUND": {404}, "CONFLICT": {409},
    "CAPABILITY_UNSUPPORTED": {422}, "RESOURCE_EXHAUSTED": {413, 429},
    "UNAVAILABLE": {503}, "DEADLINE_EXCEEDED": {504}, "OUTCOME_UNKNOWN": {503},
}
OPERATION_OPS = {"getOperation", "cancelOperation", "waitOperation"}
MUTATIONS = {"createSandbox", "closeSandbox", "submitOperation", "cancelOperation"}
REQUIRED_OPERATIONS = MUTATIONS | {
    "getInfo", "getSandbox", "attachSandbox", "readFile", "writeFile",
    "deleteFile", "listEntries", "getOperation",
}
METHODS = {"get", "put", "post", "delete", "patch", "head", "options", "trace"}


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


def resolve(contract, pointer):
    if not isinstance(pointer, str) or not pointer.startswith("#/"):
        raise ValueError(f"non-local contract reference: {pointer}")
    value = contract
    for part in pointer[2:].split("/"):
        value = value[part.replace("~1", "/").replace("~0", "~")]
    return value


def schema_validator(contract, schema):
    resource = Resource.from_contents(contract, default_specification=DRAFT202012)
    registry = Registry().with_resource(URN, resource)
    return Draft202012Validator(schema, registry=registry, format_checker=FormatChecker())


def payload_errors(contract, name, payload):
    validator = schema_validator(contract, {"$ref": f"{URN}#/components/schemas/{name}"})
    errors = [error.message for error in validator.iter_errors(payload)]
    if errors or not isinstance(payload, dict):
        return errors
    if name in {"FileContent", "WriteFileRequest"}:
        try:
            data = base64.b64decode(payload["contentBase64"], validate=True)
            if len(data) > 4194304:
                errors.append("decoded file exceeds byte budget")
            if name == "FileContent" and len(data) != payload["size"]:
                errors.append("file size differs from decoded content")
        except (ValueError, binascii.Error):
            errors.append("invalid strict base64")
    if name == "Operation":
        size = sum(len(payload.get(stream, "").encode("utf-8")) for stream in ("stdout", "stderr"))
        if size > 1048576:
            errors.append("combined output exceeds UTF-8 byte budget")
    if name == "CreateSandboxRequest":
        caps = set(payload["capabilities"])
        if "files.versioned_write" in caps and not {"files.read", "files.write"} <= caps:
            errors.append("versioned write requires file read and write")
        if "operations.cancel" in caps and "commands.execute" not in caps:
            errors.append("cancel requires command execution")
    return errors


def validate_contract(contract):
    if not isinstance(contract, dict):
        return ["OpenAPI root must be an object"]
    problems = []
    for ref in walk_refs(contract):
        try:
            resolve(contract, ref)
        except (ValueError, KeyError, IndexError, TypeError) as error:
            problems.append(f"unresolved or non-local reference: {ref}: {error}")
    if problems:
        return problems
    problems.extend(f"OpenAPI: {error.message}" for error in OpenAPIV31SpecValidator(contract).iter_errors())
    if problems:
        return problems
    if contract.get("x-contract-status") != "draft" or contract["info"]["version"] != "0.1.0":
        problems.append("expected draft contract with plain version 0.1.0")
    if contract.get("security") != [{"bearerAuth": []}]:
        problems.append("global bearer authentication is required")
        return problems
    scheme = contract["components"]["securitySchemes"].get("bearerAuth", {})
    if scheme.get("type") != "http" or scheme.get("scheme") != "bearer":
        problems.append("bearerAuth must use the HTTP bearer scheme")
    operation_ids = set()
    for path, item in contract["paths"].items():
        for method in METHODS & item.keys():
            operation = item[method]
            operation_ids.add(operation["operationId"])
            if operation["operationId"] != "getInfo" and operation.get("security", contract["security"]) != [{"bearerAuth": []}]:
                problems.append(f"{path}: resource operation bypasses authentication")
            if operation["operationId"] in MUTATIONS:
                parameters = item.get("parameters", []) + operation.get("parameters", [])
                parameters = [resolve(contract, p["$ref"]) if "$ref" in p else p for p in parameters]
                if not any(p.get("name") == "Idempotency-Key" and p.get("in") == "header" and p.get("required") for p in parameters):
                    problems.append(f"{path}: required idempotency header missing")
            if operation["operationId"] in {"createSandbox", "submitOperation", "closeSandbox"}:
                location = operation["responses"].get("202", {}).get("headers", {}).get("Location", {})
                if not location.get("required"):
                    problems.append(f"{path}: async response needs required Location")
    problems.extend(f"missing operation: {op}" for op in sorted(REQUIRED_OPERATIONS - operation_ids))
    return problems


def validate_scenarios(contract, fixtures, fixture_schema):
    Draft202012Validator.check_schema(fixture_schema)
    problems = [f"scenario schema: {error.message}" for error in schema_validator(contract, fixture_schema).iter_errors(fixtures)]
    if problems:
        return problems
    operations = {
        op["operationId"]: op
        for item in contract["paths"].values()
        for method, op in item.items() if method in METHODS
    }
    states = contract["components"]["schemas"]
    seen = set()
    for scenario in fixtures["scenarios"]:
        sid = scenario["id"]
        if sid in seen:
            problems.append(f"duplicate scenario: {sid}")
        seen.add(sid)
        bindings = {}
        closed, waited = set(), set()
        for phase in ("steps", "finally"):
            for index, step in enumerate(scenario[phase]):
                label = f"{sid}/{phase}/{index}"
                op = step["op"]
                api_op = {"waitSandbox": "getSandbox", "waitOperation": "getOperation"}.get(op, op)
                if api_op not in operations:
                    problems.append(f"{label}: unknown operation {op}")
                    continue
                if step.get("actor", scenario["actor"]) not in fixtures["actors"]:
                    problems.append(f"{label}: unknown actor")
                resource_type = (
                    "operation" if op in OPERATION_OPS or op == "submitOperation"
                    else "sandbox" if op in {"createSandbox", "getSandbox", "attachSandbox", "closeSandbox", "waitSandbox"}
                    else None
                )
                for field in ("sandbox", "operation"):
                    if field in step and bindings.get(step[field]) != field:
                        problems.append(f"{label}: unbound or wrong-kind alias {step[field]}")
                if "ifBound" in step and phase != "finally":
                    problems.append(f"{label}: ifBound only allowed in finally")
                expected = step["expect"]
                code = expected.get("errorCode")
                statuses = set(expected["statuses"])
                if code and not statuses <= HTTP_ERRORS.get(code, set()):
                    problems.append(f"{label}: error/status mismatch")
                if not code and not statuses <= {int(s) for s in operations[api_op]["responses"] if s.isdigit()}:
                    problems.append(f"{label}: undeclared success status")
                if "state" in expected:
                    state_schema = "SandboxState" if resource_type == "sandbox" else "OperationState"
                    if resource_type is None or expected["state"] not in states[state_schema]["enum"]:
                        problems.append(f"{label}: wrong resource state")
                if "sameAs" in expected and (resource_type is None or bindings.get(expected["sameAs"]) != resource_type):
                    problems.append(f"{label}: sameAs refers to wrong resource")
                if "exitCode" in expected and (
                    resource_type != "operation" or expected.get("state") not in {"succeeded", "failed"}
                    or (expected["exitCode"] == 0) != (expected["state"] == "succeeded")
                ):
                    problems.append(f"{label}: exit expectation contradicts state")
                if "paths" in expected and op != "listEntries":
                    problems.append(f"{label}: entry paths only apply to listEntries")
                if "contentBase64" in expected and op != "readFile":
                    problems.append(f"{label}: content assertion only applies to readFile")
                invalid = []
                body = operations[api_op].get("requestBody")
                if body:
                    schema = body["content"]["application/json"]["schema"]["$ref"].split("/")[-1]
                    invalid.extend(payload_errors(contract, schema, step["request"]))
                elif "request" in step:
                    problems.append(f"{label}: unexpected request body")
                if "path" in step:
                    path_schema = "DirectoryPath" if op == "listEntries" else "RelativePath"
                    invalid.extend(payload_errors(contract, path_schema, step["path"]))
                if bool(invalid) != (code == "INVALID_ARGUMENT"):
                    problems.append(f"{label}: request validity contradicts expectation: {invalid}")
                if "wait" in step and step["wait"]["pollIntervalMs"] > step["wait"]["timeoutMs"]:
                    problems.append(f"{label}: poll interval exceeds wait deadline")
                if "saveAs" in step:
                    alias = step["saveAs"]
                    if alias in bindings or op not in {"createSandbox", "submitOperation"} or code:
                        problems.append(f"{label}: invalid resource binding {alias}")
                    bindings[alias] = "sandbox" if op == "createSandbox" else "operation"
                if phase == "finally" and op == "closeSandbox":
                    closed.add(step["sandbox"])
                if phase == "finally" and op == "waitSandbox" and expected.get("state") == "closed" and step["sandbox"] in closed:
                    waited.add(step["sandbox"])
        for alias, kind in bindings.items():
            if kind == "sandbox" and alias not in waited:
                problems.append(f"{sid}: no close plus confirmed cleanup wait for {alias}")
    return problems


def validate_vectors(contract, vectors):
    problems = []
    if not isinstance(vectors, list) or len(vectors) < 12:
        return ["at least twelve schema vectors are required"]
    names = set()
    for vector in vectors:
        if vector["id"] in names:
            problems.append(f"duplicate schema vector {vector['id']}")
        names.add(vector["id"])
        valid = not payload_errors(contract, vector["schema"], vector["value"])
        if valid != vector["valid"]:
            problems.append(f"schema vector expectation failed: {vector['id']}")
    return problems


def main():
    try:
        contract = json.loads(CONTRACT.read_text(encoding="utf-8"))
        problems = validate_contract(contract)
        if not problems:
            fixtures = json.loads(FIXTURES.read_text(encoding="utf-8"))
            fixture_schema = json.loads((ROOT / "conformance/scenario.schema.json").read_text(encoding="utf-8"))
            vectors = json.loads((ROOT / "conformance/fixtures/schema-vectors.json").read_text(encoding="utf-8"))
            problems.extend(validate_scenarios(contract, fixtures, fixture_schema))
            problems.extend(validate_vectors(contract, vectors))
    except (ValueError, KeyError, TypeError, OSError) as error:
        problems = [f"invalid contract input: {error}"]
    if problems:
        print("\n".join(problems))
        return 1
    print("OpenAPI, safety policy, scenario schema/bindings, and payload vectors ok; no runtime conformance claimed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
