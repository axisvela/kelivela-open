package com.axisvela.kelivela;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ObjectNode;

import java.net.URI;
import java.net.URLEncoder;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Base64;
import java.util.List;

public final class Client {
    public static final String PROTOCOL_VERSION = "0.1.0";
    private static final ObjectMapper JSON = new ObjectMapper();

    public record Controls(String network, String isolation) {}
    public record Limits(long maxFileBytes, long maxOutputBytes, long commandTimeoutMs) {}
    public record Sandbox(String id, String state, long revision, String templateId,
                          String templateVersion, String createdAt, String expiresAt,
                          String closedAt, List<String> capabilities, Limits limits,
                          Controls controls) {}
    public record FileEntry(String path, String name, boolean isDir, long size, String version) {}
    public record Operation(String id, String sandboxId, String kind, String state,
                            long revision, String stopEvidence, Integer exitCode,
                            String stdout, String stderr, boolean truncated,
                            String errorCode, String createdAt, String updatedAt) {
        public boolean terminal() {
            return switch (state) {
                case "succeeded", "failed", "canceled", "outcome_unknown" -> true;
                default -> false;
            };
        }
    }
    public record Info(String protocolVersion, List<String> capabilities) {}
    public record CreateSandboxRequest(String templateId, String templateVersion,
                                       long ttlSeconds, List<String> capabilities,
                                       Controls requirements) {}
    public record SubmitOperationRequest(String kind, List<String> argv, String dir,
                                         Long timeoutMs, Long maxOutputBytes) {
        public SubmitOperationRequest(String kind, List<String> argv) {
            this(kind, argv, null, null, null);
        }
    }

    public static final class APIException extends Exception {
        private final int status;
        private final String code;
        private final String requestId;
        private final String operationId;

        public APIException(int status, String code, String message) {
            this(status, code, message, "", "");
        }

        public APIException(int status, String code, String message,
                            String requestId, String operationId) {
            super("kelivela: " + code + ": " + message);
            this.status = status;
            this.code = code;
            this.requestId = requestId;
            this.operationId = operationId;
        }

        public int status() { return status; }
        public String code() { return code; }
        public String requestId() { return requestId; }
        public String operationId() { return operationId; }
    }

    private final String base;
    private final String token;
    private final Duration timeout;
    private final HttpClient http;

    public Client(String baseUrl, String token) {
        this(baseUrl, token, Duration.ofSeconds(10));
    }

    public Client(String baseUrl, String token, Duration timeout) {
        if (baseUrl == null || baseUrl.isBlank()) throw new IllegalArgumentException("baseUrl is required");
        if (token == null || token.isBlank()) throw new IllegalArgumentException("token is required");
        this.base = baseUrl.replaceAll("/+$", "") + "/sandbox/v1";
        this.token = token;
        this.timeout = timeout;
        this.http = HttpClient.newBuilder().connectTimeout(timeout)
            .followRedirects(HttpClient.Redirect.NEVER).build();
    }

    public Info info() throws APIException, InterruptedException {
        JsonNode value = request("GET", "/info", null, null, null);
        return new Info(text(value, "protocolVersion"), strings(value.get("capabilities")));
    }

    public Sandbox createSandbox(String key, CreateSandboxRequest body)
            throws APIException, InterruptedException {
        requireKey(key);
        return sandbox(request("POST", "/sandboxes", null, body, key));
    }

    public Sandbox getSandbox(String id) throws APIException, InterruptedException {
        return sandbox(request("GET", "/sandboxes/" + quote(id), null, null, null));
    }

    public Sandbox attachSandbox(String id) throws APIException, InterruptedException {
        return sandbox(request("POST", "/sandboxes/" + quote(id) + "/attach", null, null, null));
    }

    public Sandbox closeSandbox(String id, String key) throws APIException, InterruptedException {
        requireKey(key);
        return sandbox(request("POST", "/sandboxes/" + quote(id) + "/close", null, null, key));
    }

    public Sandbox waitSandbox(String id, Duration limit) throws APIException, InterruptedException {
        return waitSandboxState(id, limit, false);
    }

    public Sandbox waitSandboxClosed(String id, Duration limit)
            throws APIException, InterruptedException {
        return waitSandboxState(id, limit, true);
    }

    private Sandbox waitSandboxState(String id, Duration limit, boolean closed)
            throws APIException, InterruptedException {
        long deadline = System.nanoTime() + limit.toNanos();
        while (true) {
            Sandbox current = getSandbox(id);
            if (closed ? List.of("closed", "failed", "cleanup_unknown").contains(current.state())
                       : List.of("ready", "closed", "failed", "cleanup_unknown").contains(current.state())) {
                return current;
            }
            if (System.nanoTime() >= deadline) {
                throw new APIException(504, "DEADLINE_EXCEEDED",
                    "sandbox " + id + " remained " + current.state());
            }
            Thread.sleep(50);
        }
    }

    public FileEntry writeFile(String id, String path, byte[] data, String expectedVersion)
            throws APIException, InterruptedException {
        ObjectNode body = JSON.createObjectNode();
        body.put("contentBase64", Base64.getEncoder().encodeToString(data));
        if (expectedVersion != null && !expectedVersion.isBlank()) {
            body.put("expectedVersion", expectedVersion);
        }
        return entry(request("PUT", "/sandboxes/" + quote(id) + "/files?path=" + quote(path),
            null, body, null));
    }

    public ReadResult readFile(String id, String path) throws APIException, InterruptedException {
        JsonNode value = request("GET", "/sandboxes/" + quote(id) + "/files?path=" + quote(path),
            null, null, null);
        return new ReadResult(Base64.getDecoder().decode(text(value, "contentBase64")), entry(value));
    }

    public record ReadResult(byte[] data, FileEntry entry) {}

    public List<FileEntry> listEntries(String id, String path)
            throws APIException, InterruptedException {
        JsonNode value = request("GET", "/sandboxes/" + quote(id) + "/entries?path=" + quote(path),
            null, null, null);
        List<FileEntry> out = new ArrayList<>();
        JsonNode entries = value.get("entries");
        if (entries != null && entries.isArray()) {
            for (JsonNode item : entries) out.add(entry(item));
        }
        return out;
    }

    public void deleteFile(String id, String path, boolean recursive)
            throws APIException, InterruptedException {
        String query = "/sandboxes/" + quote(id) + "/files?path=" + quote(path)
            + (recursive ? "&recursive=true" : "");
        request("DELETE", query, null, null, null);
    }

    public Operation submitOperation(String id, String key, SubmitOperationRequest body)
            throws APIException, InterruptedException {
        requireKey(key);
        return operation(request("POST", "/sandboxes/" + quote(id) + "/operations",
            null, body, key));
    }

    public Operation getOperation(String id) throws APIException, InterruptedException {
        return operation(request("GET", "/operations/" + quote(id), null, null, null));
    }

    public Operation cancelOperation(String id, String key)
            throws APIException, InterruptedException {
        requireKey(key);
        return operation(request("POST", "/operations/" + quote(id) + "/cancel",
            null, null, key));
    }

    public Operation waitOperation(String id, Duration limit)
            throws APIException, InterruptedException {
        long deadline = System.nanoTime() + limit.toNanos();
        while (true) {
            Operation current = getOperation(id);
            if (current.terminal()) return current;
            if (System.nanoTime() >= deadline) {
                throw new APIException(504, "DEADLINE_EXCEEDED",
                    "operation " + id + " remained " + current.state());
            }
            Thread.sleep(50);
        }
    }

    private JsonNode request(String method, String path, String key, Object body, String idempotency)
            throws APIException, InterruptedException {
        HttpRequest.Builder builder = HttpRequest.newBuilder(URI.create(base + path))
            .timeout(timeout).header("Authorization", "Bearer " + token)
            .header("Accept", "application/json");
        if (idempotency != null && !idempotency.isBlank()) {
            builder.header("Idempotency-Key", idempotency);
        }
        if (body == null) {
            builder.method(method, HttpRequest.BodyPublishers.noBody());
        } else {
            try {
                builder.header("Content-Type", "application/json")
                    .method(method, HttpRequest.BodyPublishers.ofString(JSON.writeValueAsString(body)));
            } catch (Exception error) {
                throw new APIException(400, "INVALID_ARGUMENT", error.getMessage());
            }
        }
        HttpResponse<String> response;
        try {
            response = http.send(builder.build(), HttpResponse.BodyHandlers.ofString());
        } catch (Exception error) {
            throw new APIException(503, "UNAVAILABLE", error.getMessage());
        }
        String text = response.body();
        if (response.statusCode() < 200 || response.statusCode() >= 300) {
            throw error(response.statusCode(), text);
        }
        if (text == null || text.isBlank()) return JSON.createObjectNode();
        try {
            return JSON.readTree(text);
        } catch (Exception error) {
            throw new APIException(502, "UNAVAILABLE", "invalid JSON response");
        }
    }

    private static APIException error(int status, String text) {
        try {
            JsonNode value = JSON.readTree(text);
            JsonNode detail = value.get("error");
            if (detail != null && detail.hasNonNull("code")) {
                return new APIException(status, text(detail, "code"), text(detail, "message"),
                    text(detail, "requestId"), text(detail, "operationId"));
            }
        } catch (Exception ignored) {
        }
        return new APIException(status, "UNAVAILABLE", "unexpected status " + status);
    }

    private static Sandbox sandbox(JsonNode value) {
        JsonNode limits = value.path("limits");
        JsonNode controls = value.get("controls");
        return new Sandbox(text(value, "id"), text(value, "state"), value.path("revision").asLong(),
            text(value, "templateId"), text(value, "templateVersion"), text(value, "createdAt"),
            text(value, "expiresAt"), text(value, "closedAt"), strings(value.get("capabilities")),
            new Limits(limits.path("maxFileBytes").asLong(), limits.path("maxOutputBytes").asLong(),
                limits.path("commandTimeoutMs").asLong()),
            controls == null || controls.isNull() ? null
                : new Controls(text(controls, "network"), text(controls, "isolation")));
    }

    private static Operation operation(JsonNode value) {
        JsonNode error = value.get("error");
        return new Operation(text(value, "id"), text(value, "sandboxId"), text(value, "kind"),
            text(value, "state"), value.path("revision").asLong(), text(value, "stopEvidence"),
            value.hasNonNull("exitCode") ? value.get("exitCode").asInt() : null,
            text(value, "stdout"), text(value, "stderr"), value.path("truncated").asBoolean(),
            error == null || error.isNull() ? null : text(error, "code"),
            text(value, "createdAt"), text(value, "updatedAt"));
    }

    private static FileEntry entry(JsonNode value) {
        return new FileEntry(text(value, "path"), text(value, "name"),
            value.path("isDir").asBoolean(), value.path("size").asLong(), text(value, "version"));
    }

    private static List<String> strings(JsonNode value) {
        List<String> out = new ArrayList<>();
        if (value != null && value.isArray()) {
            for (JsonNode item : value) out.add(item.asText());
        }
        return out;
    }

    private static String text(JsonNode value, String field) {
        JsonNode item = value == null ? null : value.get(field);
        return item == null || item.isNull() ? "" : item.asText();
    }

    private static void requireKey(String key) {
        if (key == null || key.isBlank()) throw new IllegalArgumentException("idempotency key is required");
    }

    private static String quote(String value) {
        return URLEncoder.encode(value, StandardCharsets.UTF_8).replace("+", "%20");
    }
}
