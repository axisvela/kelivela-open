import argparse
import json
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parent
FIXTURE = ROOT / "fixtures" / "client-scenarios.json"


class RunnerError(RuntimeError):
    pass


class Runner:
    def __init__(self, base_url, actors):
        self.base = base_url.rstrip("/") + "/sandbox/v1"
        self.actors = actors
        self.run_id = uuid.uuid4().hex
        self.bindings = {}

    def request(self, method, path, actor, body=None, key=None):
        data = None if body is None else json.dumps(body).encode()
        request = urllib.request.Request(self.base + path, data=data, method=method)
        request.add_header("Authorization", "Bearer " + self.actors[actor])
        if body is not None:
            request.add_header("Content-Type", "application/json")
        if key:
            request.add_header("Idempotency-Key", key)
        try:
            with urllib.request.urlopen(request, timeout=5) as response:
                payload = response.read()
                return response.status, json.loads(payload) if payload else None
        except urllib.error.HTTPError as error:
            payload = error.read()
            try:
                parsed = json.loads(payload) if payload else None
            except json.JSONDecodeError:
                parsed = None
            return error.code, parsed
        except urllib.error.URLError as error:
            raise RunnerError(f"{method} {path}: {error}") from error

    def call(self, method, path, actor, body=None, key=None):
        return self.request(method, path, actor, body, key)

    def wait(self, path, actor, expected_state, wait):
        deadline = time.monotonic() + wait["timeoutMs"] / 1000
        current = None
        while time.monotonic() < deadline:
            status, current = self.call("GET", path, actor)
            if status != 200:
                raise RunnerError(f"wait {path}: status {status} {current}")
            if current.get("state") == expected_state:
                return status, current
            if current.get("state") in {"failed", "cleanup_unknown", "closed"} and expected_state != current.get("state"):
                return status, current
            time.sleep(wait["pollIntervalMs"] / 1000)
        raise RunnerError(f"wait {path}: timeout {current}")

    def step(self, scenario, step, index):
        actor = step.get("actor", scenario["actor"])
        if actor not in self.actors:
            raise RunnerError(f"unknown actor {actor}")
        op = step["op"]
        expect = step["expect"]
        key = None
        if "key" in step:
            key = f"{self.run_id}:{scenario['id']}:{step['key']}"
        sandbox = self.bindings.get(step.get("sandbox")) if "sandbox" in step else None
        operation = self.bindings.get(step.get("operation")) if "operation" in step else None
        request = step.get("request")
        status = None
        body = None
        if op == "createSandbox":
            status, body = self.call("POST", "/sandboxes", actor, request, key)
        elif op == "getSandbox":
            status, body = self.call("GET", f"/sandboxes/{sandbox}", actor)
        elif op == "attachSandbox":
            status, body = self.call("POST", f"/sandboxes/{sandbox}/attach", actor)
        elif op == "closeSandbox":
            status, body = self.call("POST", f"/sandboxes/{sandbox}/close", actor, None, key)
        elif op == "writeFile":
            path = urllib.parse.quote(step["path"], safe="")
            status, body = self.call("PUT", f"/sandboxes/{sandbox}/files?path={path}", actor, request)
        elif op == "readFile":
            path = urllib.parse.quote(step["path"], safe="")
            status, body = self.call("GET", f"/sandboxes/{sandbox}/files?path={path}", actor)
        elif op == "listEntries":
            path = urllib.parse.quote(step.get("path", ""), safe="")
            status, body = self.call("GET", f"/sandboxes/{sandbox}/entries?path={path}", actor)
        elif op == "deleteFile":
            path = urllib.parse.quote(step["path"], safe="")
            suffix = "&recursive=true" if step.get("recursive") else ""
            status, body = self.call("DELETE", f"/sandboxes/{sandbox}/files?path={path}{suffix}", actor)
        elif op == "submitOperation":
            status, body = self.call("POST", f"/sandboxes/{sandbox}/operations", actor, request, key)
        elif op == "getOperation":
            status, body = self.call("GET", f"/operations/{operation}", actor)
        elif op == "cancelOperation":
            status, body = self.call("POST", f"/operations/{operation}/cancel", actor, None, key)
        elif op == "waitSandbox":
            status, body = self.wait(f"/sandboxes/{sandbox}", actor, expect["state"], step["wait"])
        elif op == "waitOperation":
            status, body = self.wait(f"/operations/{operation}", actor, expect["state"], step["wait"])
        else:
            raise RunnerError(f"unknown step {op}")
        self.validate(scenario, step, index, status, body)
        if "saveAs" in step:
            if not isinstance(body, dict) or "id" not in body:
                raise RunnerError(f"{scenario['id']}/{index}: saveAs without resource id")
            self.bindings[step["saveAs"]] = body["id"]

    def validate(self, scenario, step, index, status, body):
        label = f"{scenario['id']}/step/{index}"
        expect = step["expect"]
        if status not in expect["statuses"]:
            raise RunnerError(f"{label}: status {status}, want {expect['statuses']}: {body}")
        if "errorCode" in expect:
            code = body.get("error", {}).get("code") if isinstance(body, dict) else None
            if code != expect["errorCode"]:
                raise RunnerError(f"{label}: error code {code}, want {expect['errorCode']}: {body}")
            return
        if "state" in expect and body.get("state") != expect["state"]:
            raise RunnerError(f"{label}: state {body.get('state')}, want {expect['state']}")
        if "exitCode" in expect and body.get("exitCode") != expect["exitCode"]:
            raise RunnerError(f"{label}: exitCode {body.get('exitCode')}, want {expect['exitCode']}")
        if "sameAs" in expect:
            if body.get("id") != self.bindings.get(expect["sameAs"]):
                raise RunnerError(f"{label}: id {body.get('id')} differs from {expect['sameAs']}")
        if "paths" in expect:
            paths = sorted(entry["path"] for entry in body.get("entries", []))
            if paths != sorted(expect["paths"]):
                raise RunnerError(f"{label}: paths {paths}, want {expect['paths']}")
        if "contentBase64" in expect and body.get("contentBase64") != expect["contentBase64"]:
            raise RunnerError(f"{label}: content mismatch")

    def scenario(self, scenario):
        for index, step in enumerate(scenario["steps"], 1):
            self.step(scenario, step, index)

    def cleanup(self, scenario):
        failures = []
        for index, step in enumerate(scenario.get("finally", []), 1):
            alias = step.get("sandbox")
            if step.get("ifBound") and alias not in self.bindings:
                continue
            try:
                self.step(scenario, step, f"finally-{index}")
            except RunnerError as error:
                failures.append(str(error))
        return failures


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--base-url", required=True)
    parser.add_argument("--actor", action="append", default=[], metavar="NAME=TOKEN")
    parser.add_argument("--scenario", action="append", default=[])
    args = parser.parse_args()
    actors = {}
    for item in args.actor:
        name, token = item.split("=", 1)
        actors[name] = token
    fixtures = json.loads(FIXTURE.read_text(encoding="utf-8"))
    if set(actors) != set(fixtures["actors"]):
        raise RunnerError(f"actors must be {fixtures['actors']}")
    selected = set(args.scenario)
    failures = []
    for scenario in fixtures["scenarios"]:
        if selected and scenario["id"] not in selected:
            continue
        runner = Runner(args.base_url, actors)
        error = None
        try:
            runner.scenario(scenario)
            print(f"PASS {scenario['id']}")
        except RunnerError as failure:
            error = str(failure)
            print(f"FAIL {scenario['id']}: {error}")
        cleanup = runner.cleanup(scenario)
        if cleanup:
            print(f"FAIL {scenario['id']} cleanup: {'; '.join(cleanup)}")
            error = error or "cleanup failed"
        if error:
            failures.append(scenario["id"])
    if failures:
        print(f"failed: {', '.join(failures)}")
        return 1
    print("all client scenarios passed")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except RunnerError as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
