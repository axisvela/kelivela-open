# KELIVELA Java SDK

Java 21+ client for the draft `/sandbox/v1` protocol. It uses the JDK HTTP
client and Jackson for JSON.

```java
Client client = new Client("http://127.0.0.1:18080", token);
Sandbox sandbox = client.waitSandbox(client.createSandbox("run-123",
    new Client.CreateSandboxRequest("reference", "1", 60,
        List.of("files.read", "files.write", "commands.execute"),
        new Client.Controls("deny", "none"))).id(), 10);
client.writeFile(sandbox.id(), "note.txt", "hello".getBytes());
Operation op = client.waitOperation(client.submitOperation(sandbox.id(), "echo",
    new Client.SubmitOperationRequest("command", List.of("echo", "hello"))).id(), 10);
client.closeSandbox(sandbox.id(), "close-123");
```

Errors are thrown as `APIException` with HTTP status, code, request ID, and
optional operation ID. The SDK performs no provider selection and does not
prove isolation.

## Test

```sh
mvn test
```
