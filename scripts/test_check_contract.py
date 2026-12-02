import contextlib
import io
import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import check_contract


class CheckContractTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        shutil.copytree(check_contract.ROOT / "contracts", self.root / "contracts")
        shutil.copytree(check_contract.ROOT / "conformance", self.root / "conformance")
        self.contract = self.root / "contracts" / "sandbox-v1.openapi.json"
        self.fixtures = self.root / "conformance" / "fixtures" / "client-scenarios.json"
        self.patches = [
            mock.patch.object(check_contract, "ROOT", self.root),
            mock.patch.object(check_contract, "CONTRACT", self.contract),
            mock.patch.object(check_contract, "FIXTURES", self.fixtures),
        ]
        for patch in self.patches:
            patch.start()

    def tearDown(self):
        for patch in reversed(self.patches):
            patch.stop()
        self.temp.cleanup()

    def edit(self, path, callback):
        value = json.loads(path.read_text(encoding="utf-8"))
        callback(value)
        path.write_text(json.dumps(value), encoding="utf-8")

    def test_valid_draft(self):
        self.assertEqual(check_contract.main(), 0)

    def test_duplicate_operation_id(self):
        def change(value):
            value["paths"]["/sandbox/v1/info"]["get"]["operationId"] = "getSandbox"
        self.edit(self.contract, change)
        self.assertEqual(check_contract.main(), 1)

    def test_unresolved_reference(self):
        def change(value):
            value["components"]["schemas"]["Sandbox"]["properties"]["id"] = {"$ref": "#/components/schemas/Missing"}
        self.edit(self.contract, change)
        self.assertEqual(check_contract.main(), 1)

    def test_missing_error_code(self):
        def change(value):
            value["components"]["schemas"]["ErrorCode"]["enum"].remove("OUTCOME_UNKNOWN")
        self.edit(self.contract, change)
        self.assertEqual(check_contract.main(), 1)

    def test_duplicate_scenario(self):
        def change(value):
            value["scenarios"].append(value["scenarios"][0])
        self.edit(self.fixtures, change)
        self.assertEqual(check_contract.main(), 1)

    def assert_rejected(self):
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(check_contract.main(), 1)

    def test_missing_authentication(self):
        self.edit(self.contract, lambda v: v.pop("security"))
        self.assert_rejected()

    def test_resource_authentication_override(self):
        def change(value):
            value["paths"]["/sandbox/v1/sandboxes/{sandboxId}"]["get"]["security"] = []
        self.edit(self.contract, change)
        self.assert_rejected()

    def test_missing_idempotency_header(self):
        def change(value):
            value["paths"]["/sandbox/v1/sandboxes"]["post"].pop("parameters")
        self.edit(self.contract, change)
        self.assert_rejected()

    def test_standard_openapi_validation(self):
        self.edit(self.contract, lambda v: v["info"].pop("title"))
        self.assert_rejected()

    def test_no_scenarios(self):
        self.edit(self.fixtures, lambda v: v.update(scenarios=[]))
        self.assert_rejected()

    def test_unknown_scenario_operation(self):
        self.edit(self.fixtures, lambda v: v["scenarios"][0]["steps"][1].update(op="imaginary"))
        self.assert_rejected()

    def test_missing_creation_request_field(self):
        self.edit(self.fixtures, lambda v: v["scenarios"][0]["steps"][0]["request"].pop("ttlSeconds"))
        self.assert_rejected()

    def test_unknown_expected_error(self):
        self.edit(self.fixtures, lambda v: v["scenarios"][0]["steps"][-1]["expect"].update(errorCode="TYPO"))
        self.assert_rejected()

    def test_wrong_error_http_status(self):
        self.edit(self.fixtures, lambda v: v["scenarios"][0]["steps"][-1]["expect"].update(statuses=[403]))
        self.assert_rejected()

    def test_unbound_resource(self):
        self.edit(self.fixtures, lambda v: v["scenarios"][0]["steps"][1].update(sandbox="missing"))
        self.assert_rejected()

    def test_wrong_resource_kind(self):
        self.edit(self.fixtures, lambda v: v["scenarios"][1]["steps"][-1].update(operation="box"))
        self.assert_rejected()

    def test_unknown_actor(self):
        self.edit(self.fixtures, lambda v: v["scenarios"][0].update(actor="unconfigured"))
        self.assert_rejected()

    def test_cleanup_required(self):
        self.edit(self.fixtures, lambda v: v["scenarios"][0]["finally"].pop())
        self.assert_rejected()

    def test_bounded_polling(self):
        self.edit(self.fixtures, lambda v: v["scenarios"][0]["steps"][1].update(wait={"timeoutMs": 1, "pollIntervalMs": 2}))
        self.assert_rejected()

    def test_wrong_poll_state(self):
        self.edit(self.fixtures, lambda v: v["scenarios"][0]["steps"][1]["expect"].update(state="succeeded"))
        self.assert_rejected()

    def test_bad_protocol_version(self):
        self.edit(self.fixtures, lambda v: v.update(protocolVersion="0.1.0-draft"))
        self.assert_rejected()

    def test_unknown_template_version_alias(self):
        self.edit(self.fixtures, lambda v: v["scenarios"][0]["steps"][0]["request"].update(templateVersion="latest"))
        self.assert_rejected()

    def test_valid_request_cannot_expect_invalid_argument(self):
        self.edit(self.fixtures, lambda v: v["scenarios"][0]["steps"][2]["expect"].update(statuses=[400], errorCode="INVALID_ARGUMENT"))
        self.assert_rejected()

    def test_capability_dependency(self):
        self.edit(self.fixtures, lambda v: v["scenarios"][0]["steps"][0]["request"].update(capabilities=["operations.cancel"]))
        self.assert_rejected()

    def test_aggregate_output_bytes_not_characters(self):
        contract = json.loads(self.contract.read_text(encoding="utf-8"))
        vectors = json.loads((self.root / "conformance/fixtures/schema-vectors.json").read_text(encoding="utf-8"))
        operation = next(v["value"] for v in vectors if v["id"] == "succeeded-evidence")
        operation["stdout"] = "\u00e9" * 300000
        operation["stderr"] = "\u00e9" * 300000
        self.assertTrue(check_contract.payload_errors(contract, "Operation", operation))

    def test_ready_requires_effective_controls_and_expiry(self):
        contract = json.loads(self.contract.read_text(encoding="utf-8"))
        sandbox = {
            "id": "box", "state": "ready", "revision": 1,
            "templateId": "reference", "templateVersion": "1",
            "createdAt": "2026-12-02T00:00:00Z", "capabilities": ["files.read"],
            "limits": {"maxFileBytes": 1024, "maxOutputBytes": 1024, "commandTimeoutMs": 1000},
        }
        self.assertTrue(check_contract.payload_errors(contract, "Sandbox", sandbox))
        sandbox.update(expiresAt="2026-12-02T00:01:00Z", controls={"network": "deny", "isolation": "none"})
        self.assertFalse(check_contract.payload_errors(contract, "Sandbox", sandbox))

    def test_closed_requires_confirmation_timestamp(self):
        contract = json.loads(self.contract.read_text(encoding="utf-8"))
        sandbox = {
            "id": "box", "state": "closed", "revision": 2,
            "templateId": "reference", "templateVersion": "1",
            "createdAt": "2026-12-02T00:00:00Z", "capabilities": [],
            "limits": {"maxFileBytes": 1024, "maxOutputBytes": 1024, "commandTimeoutMs": 1000},
        }
        self.assertTrue(check_contract.payload_errors(contract, "Sandbox", sandbox))
        sandbox["closedAt"] = "2026-12-02T00:01:00Z"
        self.assertFalse(check_contract.payload_errors(contract, "Sandbox", sandbox))

    def test_missing_contract_file_is_a_clean_failure(self):
        self.contract.unlink()
        self.assert_rejected()

    def test_removed_request_schema_requirement(self):
        self.edit(self.contract, lambda v: v["components"]["schemas"]["CreateSandboxRequest"]["required"].remove("ttlSeconds"))
        self.assert_rejected()

    def test_missing_api_operation(self):
        self.edit(self.contract, lambda v: v["paths"].pop("/sandbox/v1/info"))
        self.assert_rejected()

    def test_async_location_required(self):
        self.edit(self.contract, lambda v: v["paths"]["/sandbox/v1/sandboxes"]["post"]["responses"]["202"].pop("headers"))
        self.assert_rejected()

    def test_failed_state_cannot_expect_zero_exit(self):
        self.edit(self.fixtures, lambda v: v["scenarios"][1]["steps"][-1]["expect"].update(state="failed", exitCode=0))
        self.assert_rejected()

    def test_file_response_cannot_compare_resource_id(self):
        self.edit(self.fixtures, lambda v: v["scenarios"][0]["steps"][3]["expect"].update(sameAs="missing"))
        self.assert_rejected()

    def test_unknown_response_properties_rejected(self):
        self.edit(self.fixtures, lambda v: v["scenarios"][0]["steps"][2]["expect"].update(contentBase64="b2s="))
        self.assert_rejected()

    def test_non_object_openapi_rejected_cleanly(self):
        self.contract.write_text("[]", encoding="utf-8")
        self.assert_rejected()

    def test_remote_contract_reference_rejected_before_validation(self):
        def change(value):
            value["components"]["schemas"]["Sandbox"]["properties"]["id"] = {"$ref": "https://example.com/schema"}
        self.edit(self.contract, change)
        with mock.patch.object(check_contract, "OpenAPIV31SpecValidator") as standard:
            self.assert_rejected()
            standard.assert_not_called()


if __name__ == "__main__":
    unittest.main()
