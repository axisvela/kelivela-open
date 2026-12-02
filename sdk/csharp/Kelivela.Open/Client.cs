using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Kelivela;

public sealed record Controls(string Network, string Isolation);
public sealed record Limits(long MaxFileBytes, long MaxOutputBytes, long CommandTimeoutMs);
public sealed record Sandbox(string Id, string State, long Revision, string TemplateId,
    string TemplateVersion, string CreatedAt, string? ExpiresAt, string? ClosedAt,
    IReadOnlyList<string> Capabilities, Limits? Limits, Controls? Controls);
public sealed record FileEntry(string Path, string Name, bool IsDir, long Size, string? Version);
public sealed record Operation(string Id, string SandboxId, string Kind, string State,
    long Revision, string? StopEvidence, int? ExitCode, string Stdout, string Stderr,
    bool Truncated, string? ErrorCode, string CreatedAt, string UpdatedAt)
{
    public bool Terminal => State is "succeeded" or "failed" or "canceled" or "outcome_unknown";
}
public sealed record Info(string ProtocolVersion, IReadOnlyList<string> Capabilities);
public sealed record CreateSandboxRequest
{
    public required string TemplateId { get; init; }
    public required string TemplateVersion { get; init; }
    public long TtlSeconds { get; init; } = 60;
    public IReadOnlyList<string> Capabilities { get; init; } = Array.Empty<string>();
    public required Controls Requirements { get; init; }
}
public sealed record SubmitOperationRequest
{
    public string Kind { get; init; } = "command";
    public required IReadOnlyList<string> Argv { get; init; }
    public string? Dir { get; init; }
    public long? TimeoutMs { get; init; }
    public long? MaxOutputBytes { get; init; }
}

public sealed class APIException : Exception
{
    public int Status { get; }
    public string Code { get; }
    public string RequestId { get; }
    public string OperationId { get; }

    public APIException(int status, string code, string message,
        string requestId = "", string operationId = "")
        : base($"kelivela: {code}: {message}")
    {
        Status = status;
        Code = code;
        RequestId = requestId;
        OperationId = operationId;
    }
}

public sealed class Client : IDisposable
{
    public const string ProtocolVersion = "0.1.0";
    private readonly string _base;
    private readonly string _token;
    private readonly HttpClient _http;

    public Client(string baseUrl, string token, HttpClient? http = null)
    {
        if (string.IsNullOrWhiteSpace(baseUrl)) throw new ArgumentException("baseUrl is required");
        if (string.IsNullOrWhiteSpace(token)) throw new ArgumentException("token is required");
        _base = baseUrl.TrimEnd('/') + "/sandbox/v1";
        _token = token;
        _http = http ?? new HttpClient(new HttpClientHandler { AllowAutoRedirect = false })
        {
            Timeout = TimeSpan.FromSeconds(10),
        };
    }

    public async Task<Info> InfoAsync(CancellationToken ct = default)
    {
        var value = await RequestAsync("GET", "/info", null, null, null, ct);
        return new Info(Str(value, "protocolVersion"), Strings(value["capabilities"]));
    }

    public async Task<Sandbox> CreateSandboxAsync(string key, CreateSandboxRequest body,
        CancellationToken ct = default)
    {
        RequireKey(key);
        return SandboxFrom(await RequestAsync("POST", "/sandboxes", null,
            JsonSerializer.SerializeToNode(body), key, ct));
    }

    public async Task<Sandbox> GetSandboxAsync(string id, CancellationToken ct = default) =>
        SandboxFrom(await RequestAsync("GET", $"/sandboxes/{Quote(id)}", null, null, null, ct));

    public async Task<Sandbox> AttachSandboxAsync(string id, CancellationToken ct = default) =>
        SandboxFrom(await RequestAsync("POST", $"/sandboxes/{Quote(id)}/attach", null, null, null, ct));

    public async Task<Sandbox> CloseSandboxAsync(string id, string key,
        CancellationToken ct = default)
    {
        RequireKey(key);
        return SandboxFrom(await RequestAsync("POST", $"/sandboxes/{Quote(id)}/close", null, null, key, ct));
    }

    public async Task<Sandbox> WaitSandboxAsync(string id, TimeSpan timeout,
        CancellationToken ct = default) => await WaitSandboxStateAsync(id, timeout, false, ct);

    public async Task<Sandbox> WaitSandboxClosedAsync(string id, TimeSpan timeout,
        CancellationToken ct = default) => await WaitSandboxStateAsync(id, timeout, true, ct);

    private async Task<Sandbox> WaitSandboxStateAsync(string id, TimeSpan timeout,
        bool closed, CancellationToken ct)
    {
        var deadline = DateTime.UtcNow + timeout;
        while (true)
        {
            var current = await GetSandboxAsync(id, ct);
            var done = closed
                ? current.State is "closed" or "failed" or "cleanup_unknown"
                : current.State is "ready" or "closed" or "failed" or "cleanup_unknown";
            if (done) return current;
            if (DateTime.UtcNow >= deadline)
                throw new APIException(504, "DEADLINE_EXCEEDED", $"sandbox {id} remained {current.State}");
            await Task.Delay(50, ct);
        }
    }

    public async Task<FileEntry> WriteFileAsync(string id, string path, byte[] data,
        string? expectedVersion = null, CancellationToken ct = default)
    {
        var body = new JsonObject { ["contentBase64"] = Convert.ToBase64String(data) };
        if (!string.IsNullOrEmpty(expectedVersion)) body["expectedVersion"] = expectedVersion;
        return EntryFrom(await RequestAsync("PUT", $"/sandboxes/{Quote(id)}/files?path={Quote(path)}",
            null, body, null, ct));
    }

    public async Task<(byte[] Data, FileEntry Entry)> ReadFileAsync(string id, string path,
        CancellationToken ct = default)
    {
        var value = await RequestAsync("GET", $"/sandboxes/{Quote(id)}/files?path={Quote(path)}",
            null, null, null, ct);
        return (Convert.FromBase64String(Str(value, "contentBase64")), EntryFrom(value));
    }

    public async Task<IReadOnlyList<FileEntry>> ListEntriesAsync(string id, string path = "",
        CancellationToken ct = default)
    {
        var value = await RequestAsync("GET", $"/sandboxes/{Quote(id)}/entries?path={Quote(path)}",
            null, null, null, ct);
        return value["entries"] is JsonArray items
            ? items.Select(item => EntryFrom(item!)).ToList()
            : Array.Empty<FileEntry>();
    }

    public async Task DeleteFileAsync(string id, string path, bool recursive = false,
        CancellationToken ct = default)
    {
        var suffix = recursive ? "&recursive=true" : "";
        await RequestAsync("DELETE", $"/sandboxes/{Quote(id)}/files?path={Quote(path)}{suffix}",
            null, null, null, ct);
    }

    public async Task<Operation> SubmitOperationAsync(string id, string key,
        SubmitOperationRequest body, CancellationToken ct = default)
    {
        RequireKey(key);
        return OperationFrom(await RequestAsync("POST", $"/sandboxes/{Quote(id)}/operations",
            null, JsonSerializer.SerializeToNode(body), key, ct));
    }

    public async Task<Operation> GetOperationAsync(string id, CancellationToken ct = default) =>
        OperationFrom(await RequestAsync("GET", $"/operations/{Quote(id)}", null, null, null, ct));

    public async Task<Operation> CancelOperationAsync(string id, string key,
        CancellationToken ct = default)
    {
        RequireKey(key);
        return OperationFrom(await RequestAsync("POST", $"/operations/{Quote(id)}/cancel",
            null, null, key, ct));
    }

    public async Task<Operation> WaitOperationAsync(string id, TimeSpan timeout,
        CancellationToken ct = default)
    {
        var deadline = DateTime.UtcNow + timeout;
        while (true)
        {
            var current = await GetOperationAsync(id, ct);
            if (current.Terminal) return current;
            if (DateTime.UtcNow >= deadline)
                throw new APIException(504, "DEADLINE_EXCEEDED", $"operation {id} remained {current.State}");
            await Task.Delay(50, ct);
        }
    }

    private async Task<JsonNode> RequestAsync(string method, string path, string? key,
        JsonNode? body, string? idempotency, CancellationToken ct)
    {
        using var request = new HttpRequestMessage(new HttpMethod(method), _base + path);
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", _token);
        if (!string.IsNullOrEmpty(idempotency)) request.Headers.Add("Idempotency-Key", idempotency);
        if (body is not null)
        {
            request.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");
        }
        HttpResponseMessage response;
        try
        {
            response = await _http.SendAsync(request, ct);
        }
        catch (Exception error)
        {
            throw new APIException(503, "UNAVAILABLE", error.Message);
        }
        using (response)
        {
            var text = await response.Content.ReadAsStringAsync(ct);
            if (!response.IsSuccessStatusCode) throw Error((int)response.StatusCode, text);
            if (string.IsNullOrWhiteSpace(text)) return new JsonObject();
            try
            {
                return JsonNode.Parse(text)!;
            }
            catch (JsonException)
            {
                throw new APIException(502, "UNAVAILABLE", "invalid JSON response");
            }
        }
    }

    private static APIException Error(int status, string text)
    {
        try
        {
            var value = JsonNode.Parse(text);
            if (value?["error"] is JsonObject detail)
            {
                return new APIException(status, Str(detail, "code"), Str(detail, "message"),
                    Str(detail, "requestId"), Str(detail, "operationId"));
            }
        }
        catch (JsonException)
        {
        }
        return new APIException(status, "UNAVAILABLE", $"unexpected status {status}");
    }

    private static Sandbox SandboxFrom(JsonNode value)
    {
        var limits = value["limits"];
        var controls = value["controls"];
        return new Sandbox(Str(value, "id"), Str(value, "state"), Long(value, "revision"),
            Str(value, "templateId"), Str(value, "templateVersion"), Str(value, "createdAt"),
            OptStr(value, "expiresAt"), OptStr(value, "closedAt"), Strings(value["capabilities"]),
            limits is null ? null : new Limits(Long(limits, "maxFileBytes"),
                Long(limits, "maxOutputBytes"), Long(limits, "commandTimeoutMs")),
            controls is null ? null : new Controls(Str(controls, "network"), Str(controls, "isolation")));
    }

    private static Operation OperationFrom(JsonNode value) => new(
        Str(value, "id"), Str(value, "sandboxId"), Str(value, "kind"), Str(value, "state"),
        Long(value, "revision"), OptStr(value, "stopEvidence"),
        value["exitCode"] is null ? null : value["exitCode"]!.GetValue<int>(),
        Str(value, "stdout"), Str(value, "stderr"), value["truncated"]?.GetValue<bool>() ?? false,
        OptStr(value["error"], "code"), Str(value, "createdAt"), Str(value, "updatedAt"));

    private static FileEntry EntryFrom(JsonNode value) => new(
        Str(value, "path"), Str(value, "name"), value["isDir"]?.GetValue<bool>() ?? false,
        Long(value, "size"), OptStr(value, "version"));

    private static string Str(JsonNode? value, string key) => value?[key]?.GetValue<string>() ?? "";
    private static string? OptStr(JsonNode? value, string key) => value?[key]?.GetValue<string>();
    private static long Long(JsonNode? value, string key) => value?[key]?.GetValue<long>() ?? 0;
    private static List<string> Strings(JsonNode? value) => value is JsonArray array
        ? array.Select(item => item?.GetValue<string>() ?? "").ToList()
        : new List<string>();
    private static void RequireKey(string key)
    {
        if (string.IsNullOrWhiteSpace(key)) throw new ArgumentException("idempotency key is required");
    }
    private static string Quote(string value) => Uri.EscapeDataString(value);
    public void Dispose() => _http.Dispose();
}
