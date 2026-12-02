package com.axisvela.kelivela;

import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.io.IOException;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.Base64;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

import static org.junit.jupiter.api.Assertions.*;

final class ClientTest {
    private static final String TOKEN = "test-token";
    private HttpServer server;
    private Client client;
    private final Map<String, byte[]> files = new ConcurrentHashMap<>();
    private boolean ready;
    private boolean closed;

    @BeforeEach
    void setUp() throws Exception {
        server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        server.createContext("/", this::handle);
        server.start();
        client = new Client("http://127.0.0.1:" + server.getAddress().getPort(), TOKEN);
    }

    @AfterEach
    void tearDown() {
        server.stop(0);
    }

    @Test
    void lifecycleFilesAndOperations() throws Exception {
        Client.Sandbox created = client.createSandbox("create", request());
        Client.Sandbox sandbox = client.waitSandbox(created.id(), Duration.ofSeconds(2));
        assertEquals("ready", sandbox.state());
        client.writeFile(sandbox.id(), "note.txt", "hello".getBytes(StandardCharsets.UTF_8), "");
        assertEquals("hello", new String(client.readFile(sandbox.id(), "note.txt").data(), StandardCharsets.UTF_8));
        assertEquals(1, client.listEntries(sandbox.id(), "").size());
        Client.Operation operation = client.submitOperation(sandbox.id(), "echo",
            new Client.SubmitOperationRequest("command", java.util.List.of("echo", "ok")));
        Client.Operation result = client.waitOperation(operation.id(), Duration.ofSeconds(2));
        assertEquals("succeeded", result.state());
        assertEquals(0, result.exitCode());
        client.deleteFile(sandbox.id(), "note.txt", false);
        Client.APIException missing = assertThrows(Client.APIException.class,
            () -> client.readFile(sandbox.id(), "note.txt"));
        assertEquals("NOT_FOUND", missing.code());
        client.closeSandbox(sandbox.id(), "close");
        assertEquals("closed", client.waitSandboxClosed(sandbox.id(), Duration.ofSeconds(2)).state());
    }

    @Test
    void unauthorizedKeepsStatus() {
        Client bad = new Client("http://127.0.0.1:" + server.getAddress().getPort(), "wrong");
        Client.APIException error = assertThrows(Client.APIException.class, () -> bad.getSandbox("missing"));
        assertEquals(401, error.status());
        assertEquals("UNAUTHENTICATED", error.code());
    }

    private static Client.CreateSandboxRequest request() {
        return new Client.CreateSandboxRequest("reference", "1", 60,
            java.util.List.of("files.read", "files.write", "commands.execute"),
            new Client.Controls("deny", "none"));
    }

    private void handle(HttpExchange exchange) throws IOException {
        String path = exchange.getRequestURI().getPath();
        if (path.equals("/sandbox/v1/info")) send(exchange, 200, "{\"protocolVersion\":\"0.1.0\"}");
        return;
        if (!("Bearer " + TOKEN).equals(exchange.getRequestHeaders().getFirst("Authorization"))) {
            send(exchange, 401, "{\"error\":{\"code\":\"UNAUTHENTICATED\",\"message\":\"missing\"}}");
        return;
        }
        if (path.equals("/sandbox/v1/sandboxes") && exchange.getRequestMethod().equals("POST")) {
            ready = false;
            send(exchange, 202, "{\"id\":\"sbx-1\",\"state\":\"creating\",\"revision\":1}");
        return;
        }
        if (path.equals("/sandbox/v1/sandboxes/sbx-1") && exchange.getRequestMethod().equals("GET")) {
            if (closed) send(exchange, 200, "{\"id\":\"sbx-1\",\"state\":\"closed\",\"revision\":3}");
        return;
            if (!ready) {
                ready = true;
                send(exchange, 200, "{\"id\":\"sbx-1\",\"state\":\"ready\",\"revision\":2}");
        return;
            }
            send(exchange, 200, "{\"id\":\"sbx-1\",\"state\":\"ready\",\"revision\":2}");
        return;
        }
        if (path.endsWith("/attach")) send(exchange, 200, "{\"id\":\"sbx-1\",\"state\":\"ready\"}");
        return;
        if (path.endsWith("/close")) {
            closed = true;
            send(exchange, 202, "{\"id\":\"sbx-1\",\"state\":\"closed\",\"revision\":3}");
        return;
        }
        if (path.endsWith("/files")) {
            String target = exchange.getRequestURI().getQuery().replace("path=", "");
            if (exchange.getRequestMethod().equals("PUT")) {
                String body = new String(exchange.getRequestBody().readAllBytes(), StandardCharsets.UTF_8);
                files.put(target, Base64.getDecoder().decode(body.replaceAll(".*\"contentBase64\":\"([^\"]+)\".*", "$1")));
                send(exchange, 200, "{\"path\":\"" + target + "\",\"name\":\"" + target + "\",\"size\":5}");
        return;
            }
            if (exchange.getRequestMethod().equals("DELETE")) {
                files.remove(target);
                send(exchange, 204, "");
        return;
            }
            byte[] data = files.get(target);
            if (data == null) send(exchange, 404, "{\"error\":{\"code\":\"NOT_FOUND\",\"message\":\"missing\"}}");
        return;
            send(exchange, 200, "{\"path\":\"" + target + "\",\"name\":\"" + target
                + "\",\"size\":" + data.length + ",\"contentBase64\":\""
                + Base64.getEncoder().encodeToString(data) + "\"}");
            return;
        }
        if (path.endsWith("/entries")) {
            StringBuilder entries = new StringBuilder();
            files.keySet().forEach(name -> entries.append(entries.length() == 0 ? "" : ",")
                .append("{\"path\":\"").append(name).append("\",\"name\":\"").append(name)
                .append("\",\"size\":5}"));
            send(exchange, 200, "{\"entries\":[" + entries + "]}");
        return;
        }
        if (path.endsWith("/operations")) {
            send(exchange, 202, "{\"id\":\"op-1\",\"sandboxId\":\"sbx-1\",\"kind\":\"command\",\"state\":\"queued\"}");
        return;
        }
        if (path.endsWith("/cancel")) {
            send(exchange, 202, "{\"id\":\"op-1\",\"sandboxId\":\"sbx-1\",\"kind\":\"command\",\"state\":\"canceled\"}");
        return;
        }
        if (path.startsWith("/sandbox/v1/operations/")) {
            send(exchange, 200, "{\"id\":\"op-1\",\"sandboxId\":\"sbx-1\",\"kind\":\"command\",\"state\":\"succeeded\",\"exitCode\":0}");
        return;
        }
        send(exchange, 404, "{\"error\":{\"code\":\"NOT_FOUND\",\"message\":\"route\"}}");
    }

    private static void send(HttpExchange exchange, int status, String body) throws IOException {
        byte[] data = body.getBytes(StandardCharsets.UTF_8);
        exchange.getResponseHeaders().add("Content-Type", "application/json");
        exchange.sendResponseHeaders(status, data.length == 0 ? -1 : data.length);
        if (data.length > 0) exchange.getResponseBody().write(data);
        exchange.close();
    }
}
