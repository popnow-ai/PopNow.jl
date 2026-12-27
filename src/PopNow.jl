module PopNow

using HTTP
using JSON
using UUIDs

export PopNowClient,
    PopNowError,
    PopNowTimeoutError,
    TERMINAL_TASK_STATES,
    list_models,
    get_model,
    quote_job,
    create_task,
    get_task,
    wait_for_task,
    list_jobs,
    retry_job,
    purge_job,
    get_usage,
    get_download_url,
    chat_completions

const DEFAULT_BASE_URL = "https://api.popnow.ai"
const TERMINAL_TASK_STATES = Set(["succeeded", "failed", "expired"])

"""
    PopNowError(message; status_code=nothing, code=nothing, request_id=nothing)

Exception raised when the PopNow API returns an HTTP error or non-200 envelope code.
"""
struct PopNowError <: Exception
    message::String
    status_code::Union{Int,Nothing}
    code::Union{Int,Nothing}
    request_id::Union{String,Nothing}
end

function PopNowError(
    message::AbstractString;
    status_code::Union{Int,Nothing} = nothing,
    code::Union{Int,Nothing} = nothing,
    request_id::Union{AbstractString,Nothing} = nothing,
)
    PopNowError(String(message), status_code, code, isnothing(request_id) ? nothing : String(request_id))
end

function Base.showerror(io::IO, err::PopNowError)
    print(io, "PopNowError: ", err.message)
    if !isnothing(err.status_code)
        print(io, " (http=", err.status_code, ")")
    end
    if !isnothing(err.code)
        print(io, " (code=", err.code, ")")
    end
    if !isnothing(err.request_id) && !isempty(err.request_id)
        print(io, " (request_id=", err.request_id, ")")
    end
end

"""
    PopNowTimeoutError(message, task_id, last_state)

Exception raised when `wait_for_task` exceeds its configured timeout.
"""
struct PopNowTimeoutError <: Exception
    message::String
    task_id::String
    last_state::String
end

function Base.showerror(io::IO, err::PopNowTimeoutError)
    print(io, "PopNowTimeoutError: ", err.message, " (task_id=", err.task_id, ", last_state=", err.last_state, ")")
end

function _default_transport(
    method::String,
    url::String,
    headers::Vector{Pair{String,String}},
    body::Union{String,Nothing},
    timeout::Float64,
)
    payload = isnothing(body) ? UInt8[] : Vector{UInt8}(codeunits(body))
    resp = HTTP.request(
        method,
        url,
        headers,
        payload;
        status_exception = false,
        readtimeout = ceil(Int, timeout),
    )
    return (Int(resp.status), String(resp.body))
end

"""
    PopNowClient(api_key; base_url="https://api.popnow.ai", timeout=60.0, transport=nothing)

Client for the PopNow API (`https://api.popnow.ai`).
"""
struct PopNowClient
    api_key::String
    base_url::String
    timeout::Float64
    transport::Function
end

function PopNowClient(
    api_key::AbstractString = get(ENV, "POPNOW_API_KEY", "");
    base_url::AbstractString = DEFAULT_BASE_URL,
    timeout::Real = 60.0,
    transport::Union{Function,Nothing} = nothing,
)
    clean_key = strip(String(api_key))
    isempty(clean_key) && throw(ArgumentError("api_key must not be empty"))
    clean_base = rstrip(strip(String(base_url)), '/')
    isempty(clean_base) && throw(ArgumentError("base_url must not be empty"))
    tf = isnothing(transport) ? _default_transport : transport
    return PopNowClient(clean_key, String(clean_base), Float64(timeout), tf)
end

function _percent_encode(s::AbstractString)
    io = IOBuffer()
    for byte in codeunits(String(s))
        c = Char(byte)
        if ('A' <= c <= 'Z') || ('a' <= c <= 'z') || ('0' <= c <= '9') || c in ('-', '_', '.', '~')
            write(io, byte)
        else
            print(io, '%', uppercase(string(byte; base = 16, pad = 2)))
        end
    end
    return String(take!(io))
end

function _build_url(base_url::String, path::String, query::Vector{Pair{String,String}})
    url = base_url * path
    if isempty(query)
        return url
    end
    qs = join([_percent_encode(k) * "=" * _percent_encode(v) for (k, v) in query], "&")
    return url * "?" * qs
end

function _try_parse_json(raw::String)
    isempty(strip(raw)) && return nothing
    try
        return JSON.parse(raw)
    catch
        return nothing
    end
end

function _send_json(
    client::PopNowClient,
    method::String,
    path::String;
    query::Vector{Pair{String,String}} = Pair{String,String}[],
    body::Union{AbstractDict,Nothing} = nothing,
    extra_headers::Vector{Pair{String,String}} = Pair{String,String}[],
)
    url = _build_url(client.base_url, path, query)
    headers = Pair{String,String}[
        "Authorization" => "Bearer " * client.api_key,
        "Accept" => "application/json",
        "User-Agent" => "PopNow.jl/0.1.0",
    ]
    payload = nothing
    if !isnothing(body)
        push!(headers, "Content-Type" => "application/json")
        payload = JSON.json(body)
    end
    append!(headers, extra_headers)

    status, resp_body = client.transport(method, url, headers, payload, client.timeout)
    parsed = _try_parse_json(resp_body)

    if status >= 400
        msg = "HTTP $status"
        code = nothing
        req_id = nothing
        if parsed isa AbstractDict
            req_id = get(parsed, "request_id", nothing)
            raw_code = get(parsed, "code", nothing)
            if raw_code isa Integer
                code = Int(raw_code)
            end
            err_obj = get(parsed, "error", nothing)
            if err_obj isa AbstractDict && haskey(err_obj, "message")
                msg = string(err_obj["message"])
            elseif haskey(parsed, "msg") && !isnothing(parsed["msg"])
                msg = string(parsed["msg"])
            elseif haskey(parsed, "message") && !isnothing(parsed["message"])
                msg = string(parsed["message"])
            end
        elseif !isempty(strip(resp_body))
            msg = strip(resp_body)
        end
        throw(PopNowError(msg; status_code = status, code = code, request_id = isnothing(req_id) ? nothing : string(req_id)))
    end

    if isnothing(parsed) && !isempty(strip(resp_body))
        throw(PopNowError("Invalid JSON response from PopNow API"; status_code = status))
    end
    return parsed
end

function _request_native(
    client::PopNowClient,
    method::String,
    path::String;
    query::Vector{Pair{String,String}} = Pair{String,String}[],
    body::Union{AbstractDict,Nothing} = nothing,
    extra_headers::Vector{Pair{String,String}} = Pair{String,String}[],
)
    envelope = _send_json(client, method, path; query = query, body = body, extra_headers = extra_headers)
    if !(envelope isa AbstractDict)
        throw(PopNowError("Expected JSON object envelope from PopNow API"))
    end
    raw_code = get(envelope, "code", nothing)
    req_id = get(envelope, "request_id", nothing)
    if raw_code isa Integer && Int(raw_code) != 200
        msg = string(get(envelope, "msg", "PopNow API error"))
        throw(PopNowError(msg; code = Int(raw_code), request_id = isnothing(req_id) ? nothing : string(req_id)))
    end
    return get(envelope, "data", nothing)
end

"""
    list_models(client; modality=nothing, provider=nothing)

List models from `GET /api/v1/models`.
"""
function list_models(
    client::PopNowClient;
    modality::Union{AbstractString,Nothing} = nothing,
    provider::Union{AbstractString,Nothing} = nothing,
)
    query = Pair{String,String}[]
    !isnothing(modality) && !isempty(modality) && push!(query, "modality" => String(modality))
    !isnothing(provider) && !isempty(provider) && push!(query, "provider" => String(provider))
    data = _request_native(client, "GET", "/api/v1/models"; query = query)
    if data isa AbstractVector
        return data
    elseif data isa AbstractDict
        return get(data, "models", get(data, "items", Any[]))
    end
    return Any[]
end

"""
    get_model(client, model)

Fetch details for a single model via `GET /api/v1/models/{model}`.
"""
function get_model(client::PopNowClient, model::AbstractString)
    clean = lstrip(String(model), '/')
    return _request_native(client, "GET", "/api/v1/models/" * clean)
end

"""
    quote_job(client, model, input; max_charge_usd=nothing)

Request an exact USD quote via `POST /api/v1/jobs/quote`.
"""
function quote_job(
    client::PopNowClient,
    model::AbstractString,
    input::AbstractDict;
    max_charge_usd::Union{AbstractString,Nothing} = nothing,
)
    body = Dict{String,Any}("model" => String(model), "input" => input)
    if !isnothing(max_charge_usd)
        body["maxChargeUsd"] = String(max_charge_usd)
    end
    return _request_native(client, "POST", "/api/v1/jobs/quote"; body = body)
end

"""
    create_task(client, model, input; quote_id=nothing, expected_cost_usd=nothing, callback_url=nothing, idempotency_key=nothing)

Create an asynchronous generation task via `POST /api/v1/jobs/createTask`.
"""
function create_task(
    client::PopNowClient,
    model::AbstractString,
    input::AbstractDict;
    quote_id::Union{AbstractString,Nothing} = nothing,
    expected_cost_usd::Union{AbstractString,Nothing} = nothing,
    callback_url::Union{AbstractString,Nothing} = nothing,
    idempotency_key::Union{AbstractString,Nothing} = nothing,
)
    body = Dict{String,Any}("model" => String(model), "input" => input)
    !isnothing(quote_id) && (body["quoteId"] = String(quote_id))
    !isnothing(expected_cost_usd) && (body["expectedCostUsd"] = String(expected_cost_usd))
    !isnothing(callback_url) && (body["callBackUrl"] = String(callback_url))

    extra = Pair{String,String}[]
    key = isnothing(idempotency_key) ? string(UUIDs.uuid4()) : String(idempotency_key)
    if !isempty(key)
        push!(extra, "Idempotency-Key" => key)
    end
    return _request_native(client, "POST", "/api/v1/jobs/createTask"; body = body, extra_headers = extra)
end

"""
    get_task(client, task_id)

Fetch task status and outputs via `GET /api/v1/jobs/recordInfo?taskId=...`.
"""
function get_task(client::PopNowClient, task_id::AbstractString)
    return _request_native(client, "GET", "/api/v1/jobs/recordInfo"; query = ["taskId" => String(task_id)])
end

"""
    wait_for_task(client, task_id; poll_interval=2.0, timeout=600.0)

Poll `get_task` until the task reaches a terminal state (`succeeded`, `failed`, or `expired`).
"""
function wait_for_task(
    client::PopNowClient,
    task_id::AbstractString;
    poll_interval::Real = 2.0,
    timeout::Real = 600.0,
)
    deadline = time() + Float64(timeout)
    while true
        record = get_task(client, task_id)
        state = record isa AbstractDict ? string(get(record, "state", "unknown")) : "unknown"
        if state in TERMINAL_TASK_STATES
            return record
        end
        remaining = deadline - time()
        if remaining <= 0.0
            throw(PopNowTimeoutError("Timed out waiting for task", String(task_id), state))
        end
        sleep(min(max(Float64(poll_interval), 0.001), remaining))
    end
end

"""
    list_jobs(client; limit=nothing, cursor=nothing, state=nothing)

List jobs via `GET /api/v1/jobs`.
"""
function list_jobs(
    client::PopNowClient;
    limit::Union{Integer,Nothing} = nothing,
    cursor::Union{AbstractString,Nothing} = nothing,
    state::Union{AbstractString,Nothing} = nothing,
)
    query = Pair{String,String}[]
    !isnothing(limit) && push!(query, "limit" => string(limit))
    !isnothing(cursor) && !isempty(cursor) && push!(query, "cursor" => String(cursor))
    !isnothing(state) && !isempty(state) && push!(query, "state" => String(state))
    return _request_native(client, "GET", "/api/v1/jobs"; query = query)
end

"""
    retry_job(client, task_id)

Retry a task via `POST /api/v1/jobs/retry`.
"""
function retry_job(client::PopNowClient, task_id::AbstractString)
    return _request_native(client, "POST", "/api/v1/jobs/retry"; body = Dict("taskId" => String(task_id)))
end

"""
    purge_job(client, task_id)

Purge task outputs via `POST /api/v1/jobs/purge`.
"""
function purge_job(client::PopNowClient, task_id::AbstractString)
    return _request_native(client, "POST", "/api/v1/jobs/purge"; body = Dict("taskId" => String(task_id)))
end

"""
    get_usage(client; from=nothing, to=nothing)

Fetch USD API usage via `GET /api/v1/usage`.
"""
function get_usage(
    client::PopNowClient;
    from::Union{AbstractString,Nothing} = nothing,
    to::Union{AbstractString,Nothing} = nothing,
)
    query = Pair{String,String}[]
    !isnothing(from) && !isempty(from) && push!(query, "from" => String(from))
    !isnothing(to) && !isempty(to) && push!(query, "to" => String(to))
    return _request_native(client, "GET", "/api/v1/usage"; query = query)
end

"""
    get_download_url(client, asset_url)

Resolve a temporary download URL via `POST /api/v1/common/download-url`.
"""
function get_download_url(client::PopNowClient, asset_url::AbstractString)
    data = _request_native(client, "POST", "/api/v1/common/download-url"; body = Dict("url" => String(asset_url)))
    if data isa AbstractString
        return String(data)
    elseif data isa AbstractDict
        resolved = get(data, "url", get(data, "downloadUrl", nothing))
        !isnothing(resolved) && return string(resolved)
    end
    throw(PopNowError("Unexpected response payload for get_download_url"))
end

"""
    chat_completions(client, model, messages; temperature=nothing, max_tokens=nothing)

Create an OpenAI-compatible chat completion via `POST /v1/chat/completions`.
"""
function chat_completions(
    client::PopNowClient,
    model::AbstractString,
    messages::AbstractVector;
    temperature::Union{Real,Nothing} = nothing,
    max_tokens::Union{Integer,Nothing} = nothing,
)
    body = Dict{String,Any}("model" => String(model), "messages" => messages)
    !isnothing(temperature) && (body["temperature"] = Float64(temperature))
    !isnothing(max_tokens) && (body["max_tokens"] = Int(max_tokens))
    return _send_json(client, "POST", "/v1/chat/completions"; body = body)
end

end # module PopNow
