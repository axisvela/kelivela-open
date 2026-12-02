package kelivela

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func testServer(t *testing.T) *httptest.Server {
	t.Helper()
	sandboxState := "creating"
	operationState := "queued"
	var file []byte
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer token" {
			w.WriteHeader(http.StatusUnauthorized)
			_, _ = w.Write([]byte(`{"error":{"code":"UNAUTHENTICATED","message":"bad token","requestId":"r1"}}`))
			return
		}
		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/sandbox/v1/info":
			_ = json.NewEncoder(w).Encode(Info{ProtocolVersion: "0.1.0", Capabilities: []string{"files.read"}})
		case r.Method == http.MethodPost && r.URL.Path == "/sandbox/v1/sandboxes":
			if r.Header.Get("Idempotency-Key") != "create" {
				w.WriteHeader(http.StatusBadRequest)
				return
			}
			sandboxState = "ready"
			_ = json.NewEncoder(w).Encode(Sandbox{
				ID: "sbx-1", State: "creating", Revision: 1, TemplateID: "reference",
				TemplateVersion: "1", CreatedAt: time.Now(),
			})
		case r.Method == http.MethodGet && r.URL.Path == "/sandbox/v1/sandboxes/sbx-1":
			_ = json.NewEncoder(w).Encode(Sandbox{ID: "sbx-1", State: sandboxState, Revision: 2})
		case r.Method == http.MethodPost && r.URL.Path == "/sandbox/v1/sandboxes/sbx-1/close":
			sandboxState = "closed"
			_ = json.NewEncoder(w).Encode(Sandbox{ID: "sbx-1", State: "closing", Revision: 3})
		case r.Method == http.MethodPut && r.URL.Path == "/sandbox/v1/sandboxes/sbx-1/files":
			var body map[string]string
			_ = json.NewDecoder(r.Body).Decode(&body)
			data, _ := base64Decode(body["contentBase64"])
			file = data
			_ = json.NewEncoder(w).Encode(FileEntry{Path: "note.txt", Name: "note.txt", Size: int64(len(data)), Version: "1"})
		case r.Method == http.MethodGet && r.URL.Path == "/sandbox/v1/sandboxes/sbx-1/files":
			_ = json.NewEncoder(w).Encode(FileContent{
				Path: "note.txt", Name: "note.txt", Size: int64(len(file)),
				Version: "1", ContentBase64: base64Encode(file),
			})
		case r.Method == http.MethodGet && r.URL.Path == "/sandbox/v1/sandboxes/sbx-1/entries":
			_ = json.NewEncoder(w).Encode(map[string]any{"entries": []FileEntry{{
				Path: "note.txt", Name: "note.txt", Size: int64(len(file)), Version: "1",
			}}})
		case r.Method == http.MethodPost && r.URL.Path == "/sandbox/v1/sandboxes/sbx-1/operations":
			operationState = "succeeded"
			_ = json.NewEncoder(w).Encode(Operation{ID: "op-1", SandboxID: "sbx-1", State: "queued", Kind: "command"})
		case r.Method == http.MethodGet && r.URL.Path == "/sandbox/v1/operations/op-1":
			exit := 0
			_ = json.NewEncoder(w).Encode(Operation{
				ID: "op-1", SandboxID: "sbx-1", State: operationState,
				Kind: "command", ExitCode: &exit, Stdout: "ok",
			})
		default:
			http.NotFound(w, r)
		}
	}))
}

func base64Encode(data []byte) string {
	return base64.StdEncoding.EncodeToString(data)
}

func base64Decode(value string) ([]byte, error) {
	return base64.StdEncoding.DecodeString(value)
}

func TestClientFlow(t *testing.T) {
	server := testServer(t)
	defer server.Close()
	client := New(server.URL, "token", server.Client())
	ctx := context.Background()
	info, err := client.Info(ctx)
	if err != nil || info.ProtocolVersion != "0.1.0" {
		t.Fatalf("info = %#v err=%v", info, err)
	}
	sandbox, err := client.CreateSandbox(ctx, "create", CreateSandboxRequest{
		TemplateID: "reference", TemplateVersion: "1", TTLSeconds: 60,
		Capabilities: []string{"commands.execute"},
		Requirements: Controls{Network: "deny", Isolation: "none"},
	})
	if err != nil || sandbox.ID != "sbx-1" {
		t.Fatalf("create = %#v err=%v", sandbox, err)
	}
	ready, err := client.WaitSandbox(ctx, sandbox.ID, time.Second)
	if err != nil || ready.State != "ready" {
		t.Fatalf("wait = %#v err=%v", ready, err)
	}
	entry, err := client.WriteFile(ctx, sandbox.ID, "note.txt", []byte("hello"), "")
	if err != nil || entry.Size != 5 {
		t.Fatalf("write = %#v err=%v", entry, err)
	}
	data, content, err := client.ReadFile(ctx, sandbox.ID, "note.txt")
	if err != nil || string(data) != "hello" || content.Version != "1" {
		t.Fatalf("read = %q %#v err=%v", data, content, err)
	}
	entries, err := client.ListEntries(ctx, sandbox.ID, "")
	if err != nil || len(entries) != 1 {
		t.Fatalf("entries = %#v err=%v", entries, err)
	}
	op, err := client.SubmitOperation(ctx, sandbox.ID, "command", SubmitOperationRequest{Kind: "command", Argv: []string{"echo", "ok"}})
	if err != nil || op.ID != "op-1" {
		t.Fatalf("submit = %#v err=%v", op, err)
	}
	done, err := client.WaitOperation(ctx, op.ID, time.Second)
	if err != nil || done.State != "succeeded" || done.Stdout != "ok" {
		t.Fatalf("operation = %#v err=%v", done, err)
	}
	if _, err := client.CloseSandbox(ctx, sandbox.ID, "close"); err != nil {
		t.Fatal(err)
	}
	closed, err := client.WaitSandboxClosed(ctx, sandbox.ID, time.Second)
	if err != nil || closed.State != "closed" {
		t.Fatalf("closed = %#v err=%v", closed, err)
	}
}

func TestClientErrorEnvelope(t *testing.T) {
	server := testServer(t)
	defer server.Close()
	client := New(server.URL, "wrong", server.Client())
	_, err := client.Info(context.Background())
	apiErr, ok := err.(*APIError)
	if !ok || apiErr.Status != http.StatusUnauthorized || apiErr.Code != "UNAUTHENTICATED" {
		t.Fatalf("error = %#v", err)
	}
}
