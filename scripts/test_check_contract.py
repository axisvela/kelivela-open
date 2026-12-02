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


if __name__ == "__main__":
    unittest.main()
