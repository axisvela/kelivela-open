include(joinpath(@__DIR__, "..", "src", "Kelivela.jl"))
using .KelivelaOpen
using JSON

files = Dict{String,Vector{UInt8}}()
state = Dict("ready" => false, "closed" => false)

function transport(method, url, headers, body)
    path = replace(url, r"^https?://[^/]+" => "")
    query = isempty(split(path, '?')) ? "" : split(path, '?')[2]
    path = split(path, '?')[1]
    target = ""
    for item in split(query, '&')
        startswith(item, "path=") && (target = item[6:end])
    end
    send = (status, payload) -> (payload === nothing ? "" : JSON.json(payload), status)
    path == "/sandbox/v1/info" && return send(200, Dict("protocolVersion" => "0.1.0"))
    path == "/sandbox/v1/sandboxes" && (state["ready"] = false; return send(202, Dict("id" => "sbx-1", "state" => "creating")))
    if path == "/sandbox/v1/sandboxes/sbx-1"
        if !state["ready"]
            state["ready"] = true
            return send(200, Dict("id" => "sbx-1", "state" => "ready"))
        end
        return send(200, Dict("id" => "sbx-1", "state" => state["closed"] ? "closed" : "ready"))
    end
    endswith(path, "/close") && (state["closed"] = true; return send(202, Dict("id" => "sbx-1", "state" => "closed")))
    if endswith(path, "/files")
        if method == "PUT"
            payload = JSON.parse(body)
            files[target] = base64decode(payload["contentBase64"])
            return send(200, Dict("path" => target, "name" => target, "size" => length(files[target])))
        elseif method == "DELETE"
            delete!(files, target)
            return send(204, nothing)
        end
        haskey(files, target) || return send(404, Dict("error" => Dict("code" => "NOT_FOUND")))
        return send(200, Dict("path" => target, "name" => target,
            "contentBase64" => base64encode(files[target])))
    end
    endswith(path, "/entries") && return send(200, Dict("entries" => [Dict("path" => name, "name" => name) for name in keys(files)]))
    endswith(path, "/operations") && return send(202, Dict("id" => "op-1", "sandboxId" => "sbx-1", "kind" => "command", "state" => "queued"))
    startswith(path, "/sandbox/v1/operations/") && return send(200, Dict("id" => "op-1", "sandboxId" => "sbx-1", "kind" => "command", "state" => "succeeded", "exitCode" => 0))
    send(404, Dict("error" => Dict("code" => "NOT_FOUND")))
end

client = Client("http://127.0.0.1:18080", "token"; transport=transport)
@assert info(client)["protocolVersion"] == "0.1.0"
sandbox = create_sandbox(client, "create", Dict(
    "templateId" => "reference", "templateVersion" => "1", "ttlSeconds" => 60,
    "capabilities" => ["files.read", "files.write", "commands.execute"],
    "requirements" => Dict("network" => "deny", "isolation" => "none")))
sandbox = wait_sandbox(client, sandbox["id"], 2)
write_file(client, sandbox["id"], "note.txt", "hello")
@assert String(read_file(client, sandbox["id"], "note.txt")[1]) == "hello"
operation = wait_operation(client, submit_operation(client, sandbox["id"], "echo",
    Dict("kind" => "command", "argv" => ["echo", "ok"]))["id"], 2)
@assert operation["exitCode"] == 0
delete_file(client, sandbox["id"], "note.txt")
try
    read_file(client, sandbox["id"], "note.txt")
    error("expected NOT_FOUND")
catch error
    @assert error isa APIError && error.code == "NOT_FOUND"
end
close_sandbox(client, sandbox["id"], "close")
@assert wait_sandbox_closed(client, sandbox["id"], 2)["state"] == "closed"
println("Julia SDK self-test passed")
