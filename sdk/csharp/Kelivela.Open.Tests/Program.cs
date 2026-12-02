using System.Net;
using System.Text;
using System.Text.Json.Nodes;
using Kelivela;

const string token = "test-token";
var handler = new FakeHandler();
using var client = new Client("http://127.0.0.1:18080", token, new HttpClient(handler)
{
    Timeout = TimeSpan.FromSeconds(5),
});
var info = await client.InfoAsync();
Assert(info.ProtocolVersion == "0.1.0", "info");
var sandbox = await client.CreateSandboxAsync("create", new CreateSandboxRequest
{
    TemplateId = "reference",
    TemplateVersion = "1",
    TtlSeconds = 60,
    Capabilities = new[] { "files.read", "files.write", "commands.execute" },
    Requirements = new Controls("deny", "none"),
});
sandbox = await client.WaitSandboxAsync(sandbox.Id, TimeSpan.FromSeconds(2));
Assert(sandbox.State == "ready", "ready");
await client.WriteFileAsync(sandbox.Id, "note.txt", Encoding.UTF8.GetBytes("hello"));
var (data, _) = await client.ReadFileAsync(sandbox.Id, "note.txt");
Assert(Encoding.UTF8.GetString(data) == "hello", "file round trip");
var entries = await client.ListEntriesAsync(sandbox.Id);
Assert(entries.Count == 1, "entries");
var operation = await client.SubmitOperationAsync(sandbox.Id, "echo", new SubmitOperationRequest
{
    Argv = new[] { "echo", "ok" },
});
operation = await client.WaitOperationAsync(operation.Id, TimeSpan.FromSeconds(2));
Assert(operation.State == "succeeded" && operation.ExitCode == 0, "operation");
await client.DeleteFileAsync(sandbox.Id, "note.txt");
try
{
    await client.ReadFileAsync(sandbox.Id, "note.txt");
    throw new Exception("expected missing file");
}
catch (APIException error)
{
    Assert(error.Code == "NOT_FOUND", "not found code");
}
await client.CloseSandboxAsync(sandbox.Id, "close");
Assert((await client.WaitSandboxClosedAsync(sandbox.Id, TimeSpan.FromSeconds(2))).State == "closed", "closed");
Console.WriteLine("C# SDK self-test passed");

static void Assert(bool condition, string label)
{
    if (!condition) throw new Exception("assertion failed: " + label);
}

sealed class FakeHandler : HttpMessageHandler
{
    private readonly Dictionary<string, byte[]> _files = new();
    private bool _ready;
    private bool _closed;

    protected override async Task<HttpResponseMessage> SendAsync(
        HttpRequestMessage request, CancellationToken ct)
    {
        var path = request.RequestUri!.AbsolutePath;
        var query = request.RequestUri.Query;
        if (path == "/sandbox/v1/info") return Json(200, new JsonObject
        {
            ["protocolVersion"] = "0.1.0",
            ["capabilities"] = new JsonArray("files.read"),
        });
        if (request.Headers.Authorization?.Parameter != "test-token")
            return Json(401, Error("UNAUTHENTICATED"));
        if (path == "/sandbox/v1/sandboxes" && request.Method == HttpMethod.Post)
        {
            _ready = false;
            return Json(202, new JsonObject { ["id"] = "sbx-1", ["state"] = "creating", ["revision"] = 1 });
        }
        if (path == "/sandbox/v1/sandboxes/sbx-1" && request.Method == HttpMethod.Get)
        {
            if (!_ready)
            {
                _ready = true;
                return Json(200, new JsonObject { ["id"] = "sbx-1", ["state"] = "ready", ["revision"] = 2 });
            }
            return Json(200, new JsonObject
            {
                ["id"] = "sbx-1",
                ["state"] = _closed ? "closed" : "ready",
                ["revision"] = 3,
            });
        }
        if (path.EndsWith("/attach"))
            return Json(200, new JsonObject { ["id"] = "sbx-1", ["state"] = "ready" });
        if (path.EndsWith("/close"))
        {
            _closed = true;
            return Json(202, new JsonObject { ["id"] = "sbx-1", ["state"] = "closed" });
        }
        if (path.EndsWith("/files"))
        {
            var target = Uri.UnescapeDataString(query.Replace("?path=", "").Split('&')[0]);
            if (request.Method == HttpMethod.Put)
            {
                var body = JsonNode.Parse(await request.Content!.ReadAsStringAsync(ct))!;
                _files[target] = Convert.FromBase64String(body["contentBase64"]!.GetValue<string>());
                return Json(200, new JsonObject { ["path"] = target, ["name"] = target, ["size"] = _files[target].Length });
            }
            if (request.Method == HttpMethod.Delete)
            {
                _files.Remove(target);
                return new HttpResponseMessage(HttpStatusCode.NoContent);
            }
            if (!_files.TryGetValue(target, out var data)) return Json(404, Error("NOT_FOUND"));
            return Json(200, new JsonObject
            {
                ["path"] = target,
                ["name"] = target,
                ["size"] = data.Length,
                ["contentBase64"] = Convert.ToBase64String(data),
            });
        }
        if (path.EndsWith("/entries"))
        {
            var items = new JsonArray();
            foreach (var item in _files)
            {
                items.Add(new JsonObject { ["path"] = item.Key, ["name"] = item.Key, ["size"] = item.Value.Length });
            }
            return Json(200, new JsonObject { ["entries"] = items });
        }
        if (path.EndsWith("/operations"))
            return Json(202, new JsonObject
            {
                ["id"] = "op-1", ["sandboxId"] = "sbx-1", ["kind"] = "command", ["state"] = "queued",
            });
        if (path.EndsWith("/cancel"))
            return Json(202, new JsonObject
            {
                ["id"] = "op-1", ["sandboxId"] = "sbx-1", ["kind"] = "command", ["state"] = "canceled",
            });
        if (path.StartsWith("/sandbox/v1/operations/"))
            return Json(200, new JsonObject
            {
                ["id"] = "op-1", ["sandboxId"] = "sbx-1", ["kind"] = "command",
                ["state"] = "succeeded", ["exitCode"] = 0,
            });
        return Json(404, Error("NOT_FOUND"));
    }

    private static JsonObject Error(string code) => new()
    {
        ["error"] = new JsonObject { ["code"] = code, ["message"] = code },
    };

    private static HttpResponseMessage Json(int status, JsonNode body) => new((HttpStatusCode)status)
    {
        Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json"),
    };
}
