Code.require_file("../lib/kelivela.ex", __DIR__)

files = :ets.new(:files, [:set, :public])
state = :ets.new(:state, [:set, :public])
:ets.insert(state, {:ready, false})
:ets.insert(state, {:closed, false})

transport = fn method, url, _headers, body ->
  path = URI.parse(url).path
  query = URI.parse(url).query || ""
  target = URI.decode_query(query)["path"] || ""

  send = fn status, payload ->
    {status, if(payload == nil, do: "", else: IO.iodata_to_binary(:json.encode(payload)))}
  end

  cond do
    path == "/sandbox/v1/info" ->
      send.(200, %{"protocolVersion" => "0.1.0"})

    path == "/sandbox/v1/sandboxes" ->
      :ets.insert(state, {:ready, false})
      send.(202, %{"id" => "sbx-1", "state" => "creating"})

    path == "/sandbox/v1/sandboxes/sbx-1" ->
      [{:ready, ready}] = :ets.lookup(state, :ready)
      [{:closed, closed}] = :ets.lookup(state, :closed)

      if not ready do
        :ets.insert(state, {:ready, true})
        send.(200, %{"id" => "sbx-1", "state" => "ready"})
      else
        send.(200, %{"id" => "sbx-1", "state" => if(closed, do: "closed", else: "ready")})
      end

    String.ends_with?(path, "/close") ->
      :ets.insert(state, {:closed, true})
      send.(202, %{"id" => "sbx-1", "state" => "closed"})

    String.ends_with?(path, "/files") ->
      case method do
        "PUT" ->
          payload = :json.decode(body)
          :ets.insert(files, {target, payload["contentBase64"]})
          send.(200, %{"path" => target, "name" => target, "size" => 5})

        "DELETE" ->
          :ets.delete(files, target)
          send.(204, nil)

        _ ->
          [{^target, data}] = :ets.lookup(files, target)
          send.(200, %{"path" => target, "name" => target, "contentBase64" => data})
      end

    String.starts_with?(path, "/sandbox/v1/operations/") ->
      send.(200, %{"id" => "op-1", "sandboxId" => "sbx-1", "kind" => "command",
        "state" => "succeeded", "exitCode" => 0})

    String.ends_with?(path, "/operations") ->
      send.(202, %{"id" => "op-1", "sandboxId" => "sbx-1", "kind" => "command", "state" => "queued"})

    String.ends_with?(path, "/entries") ->
      entries = :ets.tab2list(files) |> Enum.map(fn {name, _} -> %{"path" => name, "name" => name} end)
      send.(200, %{"entries" => entries})

    true ->
      send.(404, %{"error" => %{"code" => "NOT_FOUND"}})
  end
end

client = KelivelaOpen.new("http://127.0.0.1:18080", "token", transport)
true = KelivelaOpen.info(client)["protocolVersion"] == "0.1.0"

sandbox = KelivelaOpen.create_sandbox(client, "create", %{
  "templateId" => "reference",
  "templateVersion" => "1",
  "ttlSeconds" => 60,
  "capabilities" => ["files.read", "files.write", "commands.execute"],
  "requirements" => %{"network" => "deny", "isolation" => "none"}
})

sandbox = KelivelaOpen.wait_sandbox(client, sandbox["id"], 2)
KelivelaOpen.write_file(client, sandbox["id"], "note.txt", "hello")
{"hello", _} = KelivelaOpen.read_file(client, sandbox["id"], "note.txt")

operation = KelivelaOpen.wait_operation(client,
  KelivelaOpen.submit_operation(client, sandbox["id"], "echo",
    %{"kind" => "command", "argv" => ["echo", "ok"]})["id"], 2)

0 = operation["exitCode"]
KelivelaOpen.delete_file(client, sandbox["id"], "note.txt")
[] = KelivelaOpen.list_entries(client, sandbox["id"])
KelivelaOpen.close_sandbox(client, sandbox["id"], "close")
"closed" = KelivelaOpen.wait_sandbox(client, sandbox["id"], 2, true)["state"]
IO.puts("Elixir SDK self-test passed")
