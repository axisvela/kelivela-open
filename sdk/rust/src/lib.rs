use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::fmt;
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

pub const PROTOCOL_VERSION: &str = "0.1.0";

#[derive(Debug)]
pub struct APIError {
    pub status: u16,
    pub code: String,
    pub message: String,
    pub request_id: String,
    pub operation_id: String,
}

impl fmt::Display for APIError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(formatter, "kelivela: {}: {}", self.code, self.message)
    }
}

impl std::error::Error for APIError {}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Controls {
    pub network: String,
    pub isolation: String,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Limits {
    pub max_file_bytes: i64,
    pub max_output_bytes: i64,
    pub command_timeout_ms: i64,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Sandbox {
    pub id: String,
    pub state: String,
    pub revision: i64,
    pub template_id: String,
    pub template_version: String,
    pub created_at: String,
    pub expires_at: Option<String>,
    pub closed_at: Option<String>,
    pub capabilities: Vec<String>,
    pub limits: Limits,
    pub controls: Option<Controls>,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct FileEntry {
    pub path: String,
    pub name: String,
    pub is_dir: bool,
    pub size: i64,
    pub version: Option<String>,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Operation {
    pub id: String,
    pub sandbox_id: String,
    pub kind: String,
    pub state: String,
    pub revision: i64,
    pub stop_evidence: Option<String>,
    pub exit_code: Option<i32>,
    pub stdout: String,
    pub stderr: String,
    pub truncated: bool,
    pub error: Option<Value>,
    pub created_at: String,
    pub updated_at: String,
}

impl Operation {
    pub fn terminal(&self) -> bool {
        matches!(
            self.state.as_str(),
            "succeeded" | "failed" | "canceled" | "outcome_unknown"
        )
    }
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Info {
    pub protocol_version: String,
    pub capabilities: Vec<String>,
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CreateSandboxRequest {
    pub template_id: String,
    pub template_version: String,
    pub ttl_seconds: i64,
    pub capabilities: Vec<String>,
    pub requirements: Controls,
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SubmitOperationRequest {
    pub kind: String,
    pub argv: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub dir: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub timeout_ms: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub max_output_bytes: Option<i64>,
}

pub type Transport = Arc<dyn Fn(&str, &str, &[(&str, String)], Option<&str>) -> Result<(u16, String), APIError> + Send + Sync>;

#[derive(Clone)]
pub struct Client {
    base: String,
    token: String,
    timeout: Duration,
    transport: Option<Transport>,
}

impl Client {
    pub fn new(base_url: &str, token: &str) -> Self {
        Self::with_timeout(base_url, token, Duration::from_secs(10))
    }

    pub fn with_timeout(base_url: &str, token: &str, timeout: Duration) -> Self {
        Self {
            base: format!("{}/sandbox/v1", base_url.trim_end_matches('/')),
            token: token.to_string(),
            timeout,
            transport: None,
        }
    }

    pub fn with_transport(base_url: &str, token: &str, transport: Transport) -> Self {
        Self {
            base: format!("{}/sandbox/v1", base_url.trim_end_matches('/')),
            token: token.to_string(),
            timeout: Duration::from_secs(10),
            transport: Some(transport),
        }
    }

    pub fn info(&self) -> Result<Info, APIError> {
        Ok(serde_json::from_value(self.request("GET", "/info", None, None)?)
            .map_err(decode_error)?)
    }

    pub fn create_sandbox(&self, key: &str, request: &CreateSandboxRequest) -> Result<Sandbox, APIError> {
        require_key(key)?;
        let body = serde_json::to_value(request).map_err(decode_error)?;
        Ok(serde_json::from_value(self.request("POST", "/sandboxes", Some(body), Some(key))?)
            .map_err(decode_error)?)
    }

    pub fn get_sandbox(&self, id: &str) -> Result<Sandbox, APIError> {
        Ok(serde_json::from_value(self.request("GET", &format!("/sandboxes/{}", quote(id)), None, None)?)
            .map_err(decode_error)?)
    }

    pub fn attach_sandbox(&self, id: &str) -> Result<Sandbox, APIError> {
        Ok(serde_json::from_value(self.request("POST", &format!("/sandboxes/{}/attach", quote(id)), None, None)?)
            .map_err(decode_error)?)
    }

    pub fn close_sandbox(&self, id: &str, key: &str) -> Result<Sandbox, APIError> {
        require_key(key)?;
        Ok(serde_json::from_value(self.request("POST", &format!("/sandboxes/{}/close", quote(id)), None, Some(key))?)
            .map_err(decode_error)?)
    }

    pub fn wait_sandbox(&self, id: &str, timeout: Duration) -> Result<Sandbox, APIError> {
        self.wait_sandbox_state(id, timeout, false)
    }

    pub fn wait_sandbox_closed(&self, id: &str, timeout: Duration) -> Result<Sandbox, APIError> {
        self.wait_sandbox_state(id, timeout, true)
    }

    fn wait_sandbox_state(&self, id: &str, timeout: Duration, closed: bool) -> Result<Sandbox, APIError> {
        let deadline = Instant::now() + timeout;
        loop {
            let value = self.get_sandbox(id)?;
            let done = if closed {
                matches!(value.state.as_str(), "closed" | "failed" | "cleanup_unknown")
            } else {
                matches!(value.state.as_str(), "ready" | "closed" | "failed" | "cleanup_unknown")
            };
            if done {
                return Ok(value);
            }
            if Instant::now() >= deadline {
                return Err(APIError::new(504, "DEADLINE_EXCEEDED", format!("sandbox {id} remained {}", value.state)));
            }
            thread::sleep(Duration::from_millis(50));
        }
    }

    pub fn write_file(&self, id: &str, path: &str, data: &[u8], expected_version: &str) -> Result<FileEntry, APIError> {
        let mut body = serde_json::json!({
            "contentBase64": base64_encode(data),
        });
        if !expected_version.is_empty() {
            body["expectedVersion"] = Value::String(expected_version.to_string());
        }
        Ok(serde_json::from_value(self.request("PUT", &format!("/sandboxes/{}/files?path={}", quote(id), quote(path)), Some(body), None)?)
            .map_err(decode_error)?)
    }

    pub fn read_file(&self, id: &str, path: &str) -> Result<(Vec<u8>, FileEntry), APIError> {
        let value = self.request("GET", &format!("/sandboxes/{}/files?path={}", quote(id), quote(path)), None, None)?;
        let encoded = value["contentBase64"].as_str().unwrap_or("");
        let data = base64_decode(encoded);
        let entry = serde_json::from_value(value).map_err(decode_error)?;
        Ok((data, entry))
    }

    pub fn list_entries(&self, id: &str, path: &str) -> Result<Vec<FileEntry>, APIError> {
        let value = self.request("GET", &format!("/sandboxes/{}/entries?path={}", quote(id), quote(path)), None, None)?;
        Ok(value["entries"].as_array().map(|items| {
            items.iter().filter_map(|item| serde_json::from_value(item.clone()).ok()).collect()
        }).unwrap_or_default())
    }

    pub fn delete_file(&self, id: &str, path: &str, recursive: bool) -> Result<(), APIError> {
        let suffix = if recursive { "&recursive=true" } else { "" };
        self.request("DELETE", &format!("/sandboxes/{}/files?path={}{}", quote(id), quote(path), suffix), None, None)?;
        Ok(())
    }

    pub fn submit_operation(&self, id: &str, key: &str, request: &SubmitOperationRequest) -> Result<Operation, APIError> {
        require_key(key)?;
        let body = serde_json::to_value(request).map_err(decode_error)?;
        Ok(serde_json::from_value(self.request("POST", &format!("/sandboxes/{}/operations", quote(id)), Some(body), Some(key))?)
            .map_err(decode_error)?)
    }

    pub fn get_operation(&self, id: &str) -> Result<Operation, APIError> {
        Ok(serde_json::from_value(self.request("GET", &format!("/operations/{}", quote(id)), None, None)?)
            .map_err(decode_error)?)
    }

    pub fn cancel_operation(&self, id: &str, key: &str) -> Result<Operation, APIError> {
        require_key(key)?;
        Ok(serde_json::from_value(self.request("POST", &format!("/operations/{}/cancel", quote(id)), None, Some(key))?)
            .map_err(decode_error)?)
    }

    pub fn wait_operation(&self, id: &str, timeout: Duration) -> Result<Operation, APIError> {
        let deadline = Instant::now() + timeout;
        loop {
            let value = self.get_operation(id)?;
            if value.terminal() {
                return Ok(value);
            }
            if Instant::now() >= deadline {
                return Err(APIError::new(504, "DEADLINE_EXCEEDED", format!("operation {id} remained {}", value.state)));
            }
            thread::sleep(Duration::from_millis(50));
        }
    }

    fn request(&self, method: &str, path: &str, body: Option<Value>, key: Option<&str>) -> Result<Value, APIError> {
        let mut headers = vec![("Authorization".to_string(), format!("Bearer {}", self.token))];
        if let Some(key) = key {
            headers.push(("Idempotency-Key".to_string(), key.to_string()));
        }
        let payload = body.as_ref().map(|value| value.to_string());
        let header_refs: Vec<(&str, String)> = headers.iter().map(|(name, value)| (name.as_str(), value.clone())).collect();
        let (status, text) = if let Some(transport) = &self.transport {
            transport(method, &format!("{}{}", self.base, path), &header_refs, payload.as_deref())?
        } else {
            let agent = ureq::AgentBuilder::new().timeout(self.timeout).build();
            let mut request = agent.request(method, &format!("{}{}", self.base, path));
            for (name, value) in &headers {
                request = request.set(name, value);
            }
            let response = match payload {
                Some(payload) => request.set("Content-Type", "application/json").send_string(&payload),
                None => request.call(),
            };
            match response {
                Ok(response) => (response.status(), response.into_string().unwrap_or_default()),
                Err(ureq::Error::Status(status, response)) => (status, response.into_string().unwrap_or_default()),
                Err(error) => return Err(APIError::new(503, "UNAVAILABLE", error.to_string())),
            }
        };
        if !(200..300).contains(&status) {
            return Err(error_from_body(status, &text));
        }
        if text.trim().is_empty() {
            return Ok(Value::Object(Default::default()));
        }
        serde_json::from_str(&text).map_err(decode_error)
    }
}

impl APIError {
    fn new(status: u16, code: &str, message: impl Into<String>) -> Self {
        Self {
            status,
            code: code.to_string(),
            message: message.into(),
            request_id: String::new(),
            operation_id: String::new(),
        }
    }
}

fn error_from_body(status: u16, text: &str) -> APIError {
    if let Ok(value) = serde_json::from_str::<Value>(text) {
        if let Some(detail) = value.get("error") {
            return APIError {
                status,
                code: detail["code"].as_str().unwrap_or("UNAVAILABLE").to_string(),
                message: detail["message"].as_str().unwrap_or("").to_string(),
                request_id: detail["requestId"].as_str().unwrap_or("").to_string(),
                operation_id: detail["operationId"].as_str().unwrap_or("").to_string(),
            };
        }
    }
    APIError::new(status, "UNAVAILABLE", format!("unexpected status {status}"))
}

fn decode_error(error: impl fmt::Display) -> APIError {
    APIError::new(502, "UNAVAILABLE", error.to_string())
}

fn require_key(key: &str) -> Result<(), APIError> {
    if key.is_empty() {
        return Err(APIError::new(400, "INVALID_ARGUMENT", "idempotency key is required"));
    }
    Ok(())
}

fn quote(value: &str) -> String {
    value.bytes().map(|byte| {
        if byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_' | b'.' | b'~') {
            (byte as char).to_string()
        } else {
            format!("%{byte:02X}")
        }
    }).collect()
}

fn base64_encode(data: &[u8]) -> String {
    const ALPHABET: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::new();
    for chunk in data.chunks(3) {
        let b = [chunk[0], *chunk.get(1).unwrap_or(&0), *chunk.get(2).unwrap_or(&0)];
        out.push(ALPHABET[(b[0] >> 2) as usize] as char);
        out.push(ALPHABET[(((b[0] & 3) << 4) | (b[1] >> 4)) as usize] as char);
        out.push(if chunk.len() > 1 { ALPHABET[(((b[1] & 15) << 2) | (b[2] >> 6)) as usize] as char } else { '=' });
        out.push(if chunk.len() > 2 { ALPHABET[(b[2] & 63) as usize] as char } else { '=' });
    }
    out
}

fn base64_decode(text: &str) -> Vec<u8> {
    let mut values = Vec::new();
    for byte in text.bytes() {
        let value = match byte {
            b'A'..=b'Z' => byte - b'A',
            b'a'..=b'z' => byte - b'a' + 26,
            b'0'..=b'9' => byte - b'0' + 52,
            b'+' => 62,
            b'/' => 63,
            b'=' => break,
            _ => continue,
        };
        values.push(value);
    }
    let mut out = Vec::new();
    for chunk in values.chunks(4) {
        if chunk.len() < 2 { break; }
        out.push((chunk[0] << 2) | (chunk[1] >> 4));
        if chunk.len() > 2 { out.push(((chunk[1] & 15) << 4) | (chunk[2] >> 2)); }
        if chunk.len() > 3 { out.push(((chunk[2] & 3) << 6) | chunk[3]); }
    }
    out
}
