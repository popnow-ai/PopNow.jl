# PopNow.jl

Official Julia SDK for the [PopNow API](https://popnow.ai) — generate AI video, images, music, speech, and chat from Julia scripts and notebooks with direct pay-as-you-go USD API balance billing (failed tasks are refunded automatically).

## Installation

```julia
using Pkg
Pkg.add(url="https://github.com/popnow-ai/PopNow.jl")
```

## Quick Start

```julia
using PopNow

client = PopNowClient(ENV["POPNOW_API_KEY"])

quote_resp = quote_job(
    client,
    "alibaba/z-image-turbo/text-to-image",
    Dict("prompt" => "A sunlit glass greenhouse in Kyoto, editorial photograph"),
)
println("Estimated USD: ", quote_resp["estimatedCostUsd"])

created = create_task(
    client,
    "alibaba/z-image-turbo/text-to-image",
    Dict("prompt" => "A sunlit glass greenhouse in Kyoto, editorial photograph");
    quote_id = quote_resp["quoteId"],
    expected_cost_usd = quote_resp["estimatedCostUsd"],
    idempotency_key = "greenhouse-001",
)

record = wait_for_task(client, created["taskId"])
println("State: ", record["state"], " | Cost USD: ", get(record, "costUsd", "0"))
```

## Chat Completions

```julia
reply = chat_completions(
    client,
    "anthropic/claude-haiku-5.5/chat",
    [Dict("role" => "user", "content" => "Write a haiku about light.")],
)
println(reply["choices"][1]["message"]["content"])
```

## Supported Functions

- `list_models(client; modality=nothing, provider=nothing)` — `GET /api/v1/models`
- `get_model(client, model)` — `GET /api/v1/models/{model}`
- `quote_job(client, model, input; max_charge_usd=nothing)` — `POST /api/v1/jobs/quote`
- `create_task(client, model, input; quote_id=nothing, expected_cost_usd=nothing, callback_url=nothing, idempotency_key=nothing)` — `POST /api/v1/jobs/createTask`
- `get_task(client, task_id)` — `GET /api/v1/jobs/recordInfo`
- `wait_for_task(client, task_id; poll_interval=2.0, timeout=600.0)` — polls until terminal state (`succeeded`, `failed`, `expired`)
- `list_jobs(client; limit=nothing, cursor=nothing, state=nothing)` — `GET /api/v1/jobs`
- `retry_job(client, task_id)` — `POST /api/v1/jobs/retry`
- `purge_job(client, task_id)` — `POST /api/v1/jobs/purge`
- `get_usage(client; from=nothing, to=nothing)` — `GET /api/v1/usage`
- `get_download_url(client, asset_url)` — `POST /api/v1/common/download-url`
- `chat_completions(client, model, messages; temperature=nothing, max_tokens=nothing)` — `POST /v1/chat/completions`

## Documentation & License

- API Docs: https://popnow.ai/docs
- Support: support@popnow.ai
- License: MIT (`PopNow AI, LLC`)
