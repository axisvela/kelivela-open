import base64
import unittest

from kelivela import (
    APIError,
    Client,
    CreateSandboxRequest,
    SubmitOperationRequest,
)
from fake_server import TOKEN, serve


class ClientTests(unittest.TestCase):
    def setUp(self):
        self.server = serve()
        host, port = self.server.server_address[:2]
        self.client = Client(f"http://{host}:{port}", TOKEN)
        self.request = CreateSandboxRequest(
            template_id="reference",
            template_version="1",
            ttl_seconds=60,
            capabilities=("files.read", "files.write", "commands.execute"),
        )

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()

    def sandbox(self):
        created = self.client.create_sandbox("create", self.request)
        return self.client.wait_sandbox(created.id, 2)

    def test_info(self):
        info = self.client.info()
        self.assertEqual(info.protocol_version, "0.1.0")
        self.assertIn("files.read", info.capabilities)

    def test_sandbox_lifecycle(self):
        sandbox = self.sandbox()
        self.assertEqual(sandbox.state, "ready")
        attached = self.client.attach_sandbox(sandbox.id)
        self.assertEqual(attached.id, sandbox.id)
        closed = self.client.close_sandbox(sandbox.id, "close")
        self.assertEqual(closed.state, "closed")
        waited = self.client.wait_sandbox_closed(sandbox.id, 2)
        self.assertEqual(waited.state, "closed")

    def test_files(self):
        sandbox = self.sandbox()
        entry = self.client.write_file(sandbox.id, "dir/note.txt", b"hello")
        self.assertEqual(entry.size, 5)
        data, read = self.client.read_file(sandbox.id, "dir/note.txt")
        self.assertEqual(data, b"hello")
        self.assertEqual(read.path, "dir/note.txt")
        entries = self.client.list_entries(sandbox.id, "dir")
        self.assertEqual([item.path for item in entries], ["dir/note.txt"])
        self.client.delete_file(sandbox.id, "dir/note.txt")
        with self.assertRaises(APIError) as raised:
            self.client.read_file(sandbox.id, "dir/note.txt")
        self.assertEqual(raised.exception.code, "NOT_FOUND")

    def test_operations_and_idempotency(self):
        sandbox = self.sandbox()
        request = SubmitOperationRequest(kind="command", argv=("echo", "one"))
        first = self.client.submit_operation(sandbox.id, "same", request)
        second = self.client.submit_operation(sandbox.id, "same", request)
        self.assertEqual(first.id, second.id)
        with self.assertRaises(APIError) as raised:
            self.client.submit_operation(
                sandbox.id,
                "same",
                SubmitOperationRequest(kind="command", argv=("echo", "other")),
            )
        self.assertEqual(raised.exception.code, "CONFLICT")
        result = self.client.wait_operation(first.id, 2)
        self.assertEqual(result.state, "succeeded")
        self.assertEqual(result.exit_code, 0)
        canceled = self.client.cancel_operation(first.id, "cancel")
        self.assertEqual(canceled.state, "canceled")

    def test_missing_capability(self):
        request = CreateSandboxRequest(
            template_id="reference",
            template_version="1",
            ttl_seconds=60,
            capabilities=("files.read",),
        )
        sandbox = self.client.wait_sandbox(
            self.client.create_sandbox("no-exec", request).id, 2
        )
        with self.assertRaises(APIError) as raised:
            self.client.submit_operation(
                sandbox.id,
                "denied",
                SubmitOperationRequest(kind="command", argv=("echo", "no")),
            )
        self.assertEqual(raised.exception.status, 403)
        self.assertEqual(raised.exception.code, "PERMISSION_DENIED")

    def test_unauthorized(self):
        client = Client(self.client._base.rsplit("/sandbox/v1", 1)[0], "wrong")
        with self.assertRaises(APIError) as raised:
            client.get_sandbox("missing")
        self.assertEqual(raised.exception.status, 401)

    def test_wait_missing(self):
        with self.assertRaises(APIError) as raised:
            self.client.wait_sandbox("missing", 0.01)
        self.assertEqual(raised.exception.code, "NOT_FOUND")

    def test_content_round_trip_is_base64(self):
        sandbox = self.sandbox()
        payload = bytes(range(256))
        self.client.write_file(sandbox.id, "raw.bin", payload)
        data, _ = self.client.read_file(sandbox.id, "raw.bin")
        self.assertEqual(data, payload)
        self.assertEqual(base64.b64encode(data), base64.b64encode(payload))


if __name__ == "__main__":
    unittest.main()
