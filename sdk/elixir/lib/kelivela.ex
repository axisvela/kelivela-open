defmodule KelivelaOpen do
  @moduledoc false
  defstruct [:base, :token, :transport]

  def new(base_url, token, transport \\ nil) do
    if base_url == "" or token == "", do: raise(ArgumentError, "baseUrl and token are required")
    %__MODULE__{
      base: String.trim_trailing(base_url, "/") <> "/sandbox/v1",
      token: token,
      transport: transport || (&http_transport/4)
    }
  end

  def info(client), do: request(client, "GET", "/info")

  def create_sandbox(client, key, body) do
    require_key(key)
    request(client, "POST", "/sandboxes", body, key)
  end

  def get_sandbox(client, id), do: request(client, "GET", "/sandboxes/" <> encode_query(id))
  def attach_sandbox(client, id), do: request(client, "POST", "/sandboxes/" <> encode_query(id) <> "/attach")

  def close_sandbox(client, id, key) do
    require_key(key)
    request(client, "POST", "/sandboxes/" <> encode_query(id) <> "/close", nil, key)
  end

  def wait_sandbox(client, id, timeout, closed \\ false) do
    deadline = System.monotonic_time(:millisecond) + round(timeout * 1000)
    wait_sandbox_loop(client, id, deadline, closed)
  end

  defp wait_sandbox_loop(client, id, deadline, closed) do
    value = get_sandbox(client, id)
    states = if closed, do: ["closed", "failed", "cleanup_unknown"], else: ["ready", "closed", "failed", "cleanup_unknown"]
    if value["state"] in states do
      value
    else
      if System.monotonic_time(:millisecond) >= deadline do
        raise "kelivela: DEADLINE_EXCEEDED: sandbox #{id} remained #{value["state"]}"
      end
      Process.sleep(50)
      wait_sandbox_loop(client, id, deadline, closed)
    end
  end

  def write_file(client, id, path, data) do
    body = %{"contentBase64" => Base.encode64(data)}
    request(client, "PUT", "/sandboxes/#{encode_query(id)}/files?path=#{encode_query(path)}", body)
  end

  def read_file(client, id, path) do
    value = request(client, "GET", "/sandboxes/#{encode_query(id)}/files?path=#{encode_query(path)}")
    {Base.decode64!(value["contentBase64"] || ""), value}
  end

  def list_entries(client, id, path \\ "") do
    value = request(client, "GET", "/sandboxes/#{encode_query(id)}/entries?path=#{encode_query(path)}")
    value["entries"] || []
  end

  def delete_file(client, id, path, recursive \\ false) do
    suffix = if recursive, do: "&recursive=true", else: ""
    request(client, "DELETE", "/sandboxes/#{encode_query(id)}/files?path=#{encode_query(path)}#{suffix}")
    :ok
  end

  def submit_operation(client, id, key, body) do
    require_key(key)
    request(client, "POST", "/sandboxes/#{encode_query(id)}/operations", body, key)
  end

  def get_operation(client, id), do: request(client, "GET", "/operations/" <> encode_query(id))

  def wait_operation(client, id, timeout) do
    deadline = System.monotonic_time(:millisecond) + round(timeout * 1000)
    wait_operation_loop(client, id, deadline)
  end

  defp wait_operation_loop(client, id, deadline) do
    value = get_operation(client, id)
    if value["state"] in ["succeeded", "failed", "canceled", "outcome_unknown"] do
      value
    else
      if System.monotonic_time(:millisecond) >= deadline do
        raise "kelivela: DEADLINE_EXCEEDED: operation #{id} remained #{value["state"]}"
      end
      Process.sleep(50)
      wait_operation_loop(client, id, deadline)
    end
  end

  defp request(client, method, path, body \\ nil, key \\ nil) do
    headers = [{~c"authorization", String.to_charlist("Bearer " <> client.token)}]
    headers = if key, do: [{~c"idempotency-key", String.to_charlist(key)} | headers], else: headers
    {payload, headers} =
      if body do
        {IO.iodata_to_binary(:json.encode(body)), [{~c"content-type", ~c"application/json"} | headers]}
      else
        {nil, headers}
      end

    {status, text} = client.transport.(method, client.base <> path, headers, payload)

    if status < 200 or status >= 300 do
      detail = safe_decode(text)
      code = get_in(detail, ["error", "code"]) || "UNAVAILABLE"
      message = get_in(detail, ["error", "message"]) || "unexpected status #{status}"
      raise "kelivela: #{code}: #{message}"
    end

    if String.trim(text) == "", do: %{}, else: safe_decode(text)
  end

  defp http_transport(method, url, headers, body) do
    :inets.start()
    :ssl.start()
    request = {String.to_charlist(url), headers, ~c"application/json", body || ~c""}
    {:ok, {{_, status, _}, _headers, response}} =
      :httpc.request(String.downcase(method) |> String.to_atom(), request, [], body_format: :binary)
    {status, response}
  end

  defp safe_decode(text) do
    try do
      :json.decode(text)
    rescue
      _ -> %{}
    end
  end

  defp require_key(key) when is_binary(key) and key != "", do: :ok
  defp require_key(_), do: raise(ArgumentError, "idempotencyKey is required")

  defp encode_query(value), do: URI.encode_www_form(value)
end
