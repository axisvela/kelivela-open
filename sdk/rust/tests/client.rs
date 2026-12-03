use kelivela_open::*;
use serde_json::json;
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

#[test]
fn lifecycle_files_and_operations() {
    let files = Arc::new(Mutex::new(HashMap::<String, Vec<u8>>::new()));
    let state = Arc::new(Mutex::new((false, false)));
    let transport: Transport = {
        let files = Arc::clone(&files);
        let state = Arc::clone(&state);
        Arc::new(move |method: &str, url: &str, _headers: &[(&str, String)], body: Option<&str>| {
            let path = url.split("://").nth(1).unwrap_or("").splitn(2, '/').nth(1).unwrap_or("");
            let path = format!("/{path}");
            let path = path.split('?').next().unwrap_or("").to_string();
            let query = url.splitn(2, '?').nth(1).unwrap_or("");
            let target = query.split('&').find_map(|item| item.strip_prefix("path=")).unwrap_or("").to_string();
            let json = |status: u16, value: serde_json::Value| Ok((status, value.to_string()));
            if path == "/sandbox/v1/info" {
                return json(200, json!({"protocolVersion":"0.1.0","capabilities":["files.read"]}));
            }
            if path == "/sandbox/v1/sandboxes" {
                state.lock().unwrap().0 = false;
                return json(202, json!({"id":"sbx-1","state":"creating"}));
            }
            if path == "/sandbox/v1/sandboxes/sbx-1" {
                let mut guard = state.lock().unwrap();
                if !guard.0 { guard.0 = true; return json(200, json!({"id":"sbx-1","state":"ready"})); }
                return json(200, json!({"id":"sbx-1","state": if guard.1 {"closed"} else {"ready"}}));
            }
            if path.ends_with("/close") {
                state.lock().unwrap().1 = true;
                return json(202, json!({"id":"sbx-1","state":"closed"}));
            }
            if path.ends_with("/files") {
                let mut store = files.lock().unwrap();
                match method {
                    "PUT" => {
                        let body: serde_json::Value = serde_json::from_str(body.unwrap()).unwrap();
                        let data = body["contentBase64"].as_str().unwrap().as_bytes().to_vec();
                        store.insert(target.clone(), data);
                        return json(200, json!({"path":target,"name":target,"size":5}));
                    }
                    "DELETE" => { store.remove(&target); return Ok((204, String::new())); }
                    _ => {
                        let Some(data) = store.get(&target) else {
                            return json(404, json!({"error":{"code":"NOT_FOUND"}}));
                        };
                        let encoded = String::from_utf8(data.clone()).unwrap();
                        return json(200, json!({"path":target,"name":target,"contentBase64":encoded}));
                    }
                }
            }
            if path.ends_with("/entries") {
                let store = files.lock().unwrap();
                let entries: Vec<_> = store.keys().map(|name| json!({"path":name,"name":name})).collect();
                return json(200, json!({"entries":entries}));
            }
            if path.ends_with("/operations") {
                return json(202, json!({"id":"op-1","sandboxId":"sbx-1","kind":"command","state":"queued"}));
            }
            if path.starts_with("/sandbox/v1/operations/") {
                return json(200, json!({"id":"op-1","sandboxId":"sbx-1","kind":"command","state":"succeeded","exitCode":0}));
            }
            json(404, json!({"error":{"code":"NOT_FOUND"}}))
        })
    };
    let client = Client::with_transport("http://127.0.0.1:18080", "token", transport);
    assert_eq!(client.info().unwrap().protocol_version, "0.1.0");
    let sandbox = client.wait_sandbox(
        &client.create_sandbox("create", &CreateSandboxRequest {
            template_id: "reference".into(), template_version: "1".into(), ttl_seconds: 60,
            capabilities: vec!["files.read".into()],
            requirements: Controls { network: "deny".into(), isolation: "none".into() },
        }).unwrap().id, std::time::Duration::from_secs(2)).unwrap();
    client.write_file(&sandbox.id, "note.txt", b"hello", "").unwrap();
    assert_eq!(client.read_file(&sandbox.id, "note.txt").unwrap().0, b"hello");
    let operation = client.wait_operation(
        &client.submit_operation(&sandbox.id, "echo", &SubmitOperationRequest {
            kind: "command".into(), argv: vec!["echo".into(), "ok".into()],
            dir: None, timeout_ms: None, max_output_bytes: None,
        }).unwrap().id, std::time::Duration::from_secs(2)).unwrap();
    assert_eq!(operation.exit_code, Some(0));
    client.delete_file(&sandbox.id, "note.txt", false).unwrap();
    assert_eq!(client.read_file(&sandbox.id, "note.txt").unwrap_err().code, "NOT_FOUND");
    client.close_sandbox(&sandbox.id, "close").unwrap();
    assert_eq!(client.wait_sandbox_closed(&sandbox.id, std::time::Duration::from_secs(2)).unwrap().state, "closed");
}
