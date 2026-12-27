using Test
using JSON
using PopNow

@testset "PopNow.jl" begin
    @testset "Rejects empty API key" begin
        @test_throws ArgumentError PopNowClient("   ")
    end

    @testset "list_models and get_model" begin
        mock = (method, url, headers, body, timeout) -> begin
            hdrs = Dict(headers)
            @test hdrs["Authorization"] == "Bearer sk-popnow-test"
            if startswith(url, "https://api.popnow.ai/api/v1/models?")
                @test occursin("modality=text-to-image", url)
                return (
                    200,
                    JSON.json(Dict(
                        "code" => 200,
                        "msg" => "ok",
                        "request_id" => "req-1",
                        "data" => [
                            Dict("id" => "alibaba/z-image-turbo/text-to-image", "modality" => "text-to-image"),
                        ],
                    )),
                )
            elseif url == "https://api.popnow.ai/api/v1/models/alibaba/z-image-turbo/text-to-image"
                return (
                    200,
                    JSON.json(Dict(
                        "code" => 200,
                        "msg" => "ok",
                        "data" => Dict("id" => "alibaba/z-image-turbo/text-to-image", "name" => "Z-Image Turbo"),
                    )),
                )
            end
            return (404, "not found")
        end

        client = PopNowClient("sk-popnow-test"; transport = mock)
        models = list_models(client; modality = "text-to-image")
        @test length(models) == 1
        @test models[1]["id"] == "alibaba/z-image-turbo/text-to-image"

        detail = get_model(client, "alibaba/z-image-turbo/text-to-image")
        @test detail["name"] == "Z-Image Turbo"
    end

    @testset "quote_job, create_task, and wait_for_task" begin
        polls = Ref(0)
        mock = (method, url, headers, body, timeout) -> begin
            hdrs = Dict(headers)
            if url == "https://api.popnow.ai/api/v1/jobs/quote"
                req = JSON.parse(body)
                @test req["model"] == "kling/3.0/text-to-video"
                @test req["maxChargeUsd"] == "1.00"
                return (
                    200,
                    JSON.json(Dict(
                        "code" => 200,
                        "msg" => "ok",
                        "data" => Dict(
                            "quoteId" => "q-10",
                            "estimatedCostUsd" => "0.4200",
                            "maxChargeUsd" => "1.00",
                        ),
                    )),
                )
            elseif url == "https://api.popnow.ai/api/v1/jobs/createTask"
                @test hdrs["Idempotency-Key"] == "idem-jl-1"
                req = JSON.parse(body)
                @test req["quoteId"] == "q-10"
                @test req["expectedCostUsd"] == "0.4200"
                @test req["callBackUrl"] == "https://example.com/hook"
                return (
                    200,
                    JSON.json(Dict(
                        "code" => 200,
                        "msg" => "ok",
                        "data" => Dict("taskId" => "task-77", "state" => "pending"),
                    )),
                )
            elseif startswith(url, "https://api.popnow.ai/api/v1/jobs/recordInfo?")
                @test occursin("taskId=task-77", url)
                polls[] += 1
                state = polls[] < 2 ? "running" : "succeeded"
                return (
                    200,
                    JSON.json(Dict(
                        "code" => 200,
                        "msg" => "ok",
                        "data" => Dict(
                            "taskId" => "task-77",
                            "state" => state,
                            "costUsd" => state == "succeeded" ? "0.4200" : nothing,
                            "output" => Dict("url" => "https://cdn.popnow.ai/out.mp4"),
                        ),
                    )),
                )
            end
            return (404, "not found")
        end

        client = PopNowClient("sk-popnow-test"; transport = mock)
        q = quote_job(client, "kling/3.0/text-to-video", Dict("prompt" => "Ocean waves"); max_charge_usd = "1.00")
        @test q["quoteId"] == "q-10"
        @test q["estimatedCostUsd"] == "0.4200"

        created = create_task(
            client,
            "kling/3.0/text-to-video",
            Dict("prompt" => "Ocean waves");
            quote_id = q["quoteId"],
            expected_cost_usd = q["estimatedCostUsd"],
            callback_url = "https://example.com/hook",
            idempotency_key = "idem-jl-1",
        )
        @test created["taskId"] == "task-77"

        record = wait_for_task(client, "task-77"; poll_interval = 0.005, timeout = 2.0)
        @test polls[] == 2
        @test record["state"] == "succeeded"
        @test record["costUsd"] == "0.4200"
    end

    @testset "chat_completions, usage, download_url, and errors" begin
        mock = (method, url, headers, body, timeout) -> begin
            if url == "https://api.popnow.ai/v1/chat/completions"
                req = JSON.parse(body)
                @test req["model"] == "anthropic/claude-haiku-5.5/chat"
                return (
                    200,
                    JSON.json(Dict(
                        "id" => "chatcmpl-1",
                        "model" => "anthropic/claude-haiku-5.5/chat",
                        "choices" => [
                            Dict("index" => 0, "message" => Dict("role" => "assistant", "content" => "Hello Julia")),
                        ],
                    )),
                )
            elseif url == "https://api.popnow.ai/api/v1/usage"
                return (
                    200,
                    JSON.json(Dict(
                        "code" => 200,
                        "msg" => "ok",
                        "data" => Dict("totalCostUsd" => "2.5000", "balanceUsd" => "27.5000"),
                    )),
                )
            elseif url == "https://api.popnow.ai/api/v1/common/download-url"
                return (
                    200,
                    JSON.json(Dict(
                        "code" => 200,
                        "msg" => "ok",
                        "data" => Dict("url" => "https://cdn.popnow.ai/signed.png"),
                    )),
                )
            elseif url == "https://api.popnow.ai/api/v1/jobs/retry"
                return (
                    200,
                    JSON.json(Dict("code" => 402, "msg" => "Insufficient USD API balance", "request_id" => "req-bal")),
                )
            end
            return (401, JSON.json(Dict("error" => Dict("message" => "Unauthorized"))))
        end

        client = PopNowClient("sk-popnow-test"; transport = mock)
        chat = chat_completions(
            client,
            "anthropic/claude-haiku-5.5/chat",
            [Dict("role" => "user", "content" => "Hi")],
        )
        @test chat["choices"][1]["message"]["content"] == "Hello Julia"

        usage = get_usage(client)
        @test usage["balanceUsd"] == "27.5000"

        dl = get_download_url(client, "https://cdn.popnow.ai/raw.png")
        @test dl == "https://cdn.popnow.ai/signed.png"

        @test_throws PopNowError retry_job(client, "task-1")
    end
end
