module KelivelaOpen

using Base64
using Downloads
using JSON

export APIError, Client, request, create_sandbox, get_sandbox, attach_sandbox,
    close_sandbox, wait_sandbox, wait_sandbox_closed, read_file, write_file,
    list_entries, delete_file, submit_operation, get_operation, cancel_operation,
    wait_operation

const PROTOCOL_VERSION = "0.1.0"

struct APIError <: Exception
    status::Int
    code::String
    message::String
    request_id::String
    operation_id::String
end

Base.showerror(io::IO, error::APIError) =
    print(io, "kelivela: ", error.code, ": ", error.message)

mutable struct Client
    base::String
    token::String
    transport::Function
end

function Client(base_url::AbstractString, token::AbstractString;
    transport::Union{Nothing,Function}=nothing)
    isempty(base_url) && throw(ArgumentError("baseUrl is required"))
    isempty(token) && throw(ArgumentError("token is required"))
    selected = transport === nothing ? default_transport : transport
    Client(rstrip(base_url, '/') * "/sandbox/v1", String(token), selected)
end

function default_transport(method, url, headers, body)
    endpoint = Downloads.Request(url; method=method, headers=headers,
        input=body === nothing ? nothing : body)
    io = IOBuffer()
    response = Downloads.request(endpoint, output=io)
    String(take!(io)), response.status
end

function request(client::Client, method::AbstractString, path::AbstractString;
    query=Dict{String,String}(), body=nothing, key::AbstractString="")
    url = client.base * path
    if !isempty(query)
        url *= "?" * join(["$(k)=$(escape(v))" for (k, v) in query], "&")
    end
    headers = ["Authorization" => "Bearer $(client.token)"]
    isempty(key) || push!(headers, "Idempotency-Key" => key)
    payload = nothing
    if body !== nothing
        push!(headers, "Content-Type" => "application/json")
        payload = JSON.json(body)
    end
    text, status = client.transport(method, url, headers, payload)
    if status < 200 || status >= 300
        detail = try
            JSON.parse(text)
        catch
            nothing
        end
        code = detail isa Dict && haskey(detail, "error") ? get(detail["error"], "code", "UNAVAILABLE") : "UNAVAILABLE"
        message = detail isa Dict && haskey(detail, "error") ? get(detail["error"], "message", "") : "unexpected status $status"
        request_id = detail isa Dict && haskey(detail, "error") ? get(detail["error"], "requestId", "") : ""
        operation_id = detail isa Dict && haskey(detail, "error") ? get(detail["error"], "operationId", "") : ""
        throw(APIError(status, code, message, request_id, operation_id))
    end
    isempty(strip(text)) ? Dict{String,Any}() : JSON.parse(text)
end

info(client::Client) = request(client, "GET", "/info")

function create_sandbox(client::Client, key::AbstractString, body)
    isempty(key) && throw(ArgumentError("idempotencyKey is required"))
    request(client, "POST", "/sandboxes"; body=body, key=key)
end

get_sandbox(client::Client, id) = request(client, "GET", "/sandboxes/$(escape(id))")
attach_sandbox(client::Client, id) = request(client, "POST", "/sandboxes/$(escape(id))/attach")

function close_sandbox(client::Client, id, key)
    isempty(key) && throw(ArgumentError("idempotencyKey is required"))
    request(client, "POST", "/sandboxes/$(escape(id))/close"; key=key)
end

function wait_sandbox(client::Client, id, timeout; closed=false, poll=0.05)
    deadline = time() + timeout
    while true
        value = get_sandbox(client, id)
        states = closed ? ["closed", "failed", "cleanup_unknown"] :
            ["ready", "closed", "failed", "cleanup_unknown"]
        value["state"] in states && return value
        time() >= deadline && throw(APIError(504, "DEADLINE_EXCEEDED",
            "sandbox $id remained $(value["state"])", "", ""))
        sleep(poll)
    end
end

wait_sandbox_closed(client::Client, id, timeout; kwargs...) =
    wait_sandbox(client, id, timeout; closed=true, kwargs...)

function write_file(client::Client, id, path, data; expected_version="")
    body = Dict("contentBase64" => base64encode(data))
    isempty(expected_version) || (body["expectedVersion"] = expected_version)
    request(client, "PUT", "/sandboxes/$(escape(id))/files"; query=Dict("path" => path), body=body)
end

function read_file(client::Client, id, path)
    value = request(client, "GET", "/sandboxes/$(escape(id))/files"; query=Dict("path" => path))
    (base64decode(get(value, "contentBase64", "")), value)
end

function list_entries(client::Client, id, path="")
    value = request(client, "GET", "/sandboxes/$(escape(id))/entries"; query=Dict("path" => path))
    get(value, "entries", Any[])
end

function delete_file(client::Client, id, path; recursive=false)
    query = Dict("path" => path)
    recursive && (query["recursive"] = "true")
    request(client, "DELETE", "/sandboxes/$(escape(id))/files"; query=query)
    nothing
end

function submit_operation(client::Client, id, key, body)
    isempty(key) && throw(ArgumentError("idempotencyKey is required"))
    request(client, "POST", "/sandboxes/$(escape(id))/operations"; body=body, key=key)
end

get_operation(client::Client, id) = request(client, "GET", "/operations/$(escape(id))")

function cancel_operation(client::Client, id, key)
    isempty(key) && throw(ArgumentError("idempotencyKey is required"))
    request(client, "POST", "/operations/$(escape(id))/cancel"; key=key)
end

function wait_operation(client::Client, id, timeout; poll=0.05)
    deadline = time() + timeout
    while true
        value = get_operation(client, id)
        value["state"] in ["succeeded", "failed", "canceled", "outcome_unknown"] && return value
        time() >= deadline && throw(APIError(504, "DEADLINE_EXCEEDED",
            "operation $id remained $(value["state"])", "", ""))
        sleep(poll)
    end
end

escape(value::AbstractString) = replace(value, r"([^A-Za-z0-9_.~-])" => s -> "%" * uppercase(string(codeunit(s, 1); base=16)))

end
