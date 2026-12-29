using Test
using JSON
using PopNow

@testset "PopNow.jl" begin
    @testset "Rejects empty API key" begin
        @test_throws ArgumentError PopNowClient("   ")
    end

    @testset "Credentials stay out of client displays and validation failures" begin
        key = "fixture-invalid"
        @test !occursin(key, repr(PopNowClient(key)))
        @test !occursin(key, sprint(show, MIME"text/plain"(), PopNowClient(key)))
        @test_throws ArgumentError PopNowClient("$key\r\ninvalid")
        @test_throws ArgumentError PopNowClient(key; timeout = Inf)
        @test_throws ArgumentError PopNowClient(key; timeout = 0)
        for url in ["/relative", "http://example.test", "http://127.example.test",
                    "https://user:$key@example.test", "https://example.test?q=$key", "https://example.test/#$key"]
            err = try
                PopNowClient(key; base_url = url)
            catch e
                e
            end
            @test err isa ArgumentError
            @test !occursin(key, sprint(showerror, err))
        end
    end

    @testset "Prefix and query normalization, bearer header and timeout" begin
        mock = (method, url, headers, body, timeout) -> begin
            @test method == "GET"
            @test url == "https://example.test/gateway/api/v1/jobs/recordInfo?taskId=a%2Bb%20%26%20c"
            @test filter(h -> first(h) == "Authorization", headers) == ["Authorization" => "Bearer fixture-url"]
            @test timeout == 2.5
            return (200, """{"code":200,"data":{"state":"succeeded"}}""")
        end
        client = PopNowClient("  fixture-url  "; base_url = " https://example.test/gateway/// ",
                             timeout = 2.5, transport = mock)
        @test get_task(client, "a+b & c")["state"] == "succeeded"
    end

    @testset "HTTP and business errors redact response fields" begin
        key = "fixture-rejection"
        for status in [401, 200]
            mock = (method, url, headers, body, timeout) -> begin
                msg = Dict(headers)["Authorization"] * " rejected " * key
                return (status, JSON.json(Dict(
                    "code" => 401, "msg" => msg, "error" => Dict("message" => msg), "request_id" => "req-$key",
                )))
            end
            client = PopNowClient(key; transport = mock)
            err = try
                get_usage(client)
            catch e
                e
            end
            @test err isa PopNowError
            @test err.code == 401
            @test err.status_code === (status == 200 ? nothing : status)
            @test occursin("rejected", err.message)
            @test startswith(err.request_id, "req-")
            @test !occursin(key, sprint(showerror, err))
            @test !occursin(key, repr(err))
        end
    end

    @testset "No implicit retry on gateway or transport failure" begin
        for status in [307, 503, 0]
            calls = Ref(0)
            mock = (method, url, headers, body, timeout) -> begin
                calls[] += 1
                auth = Dict(headers)["Authorization"]
                status == 0 && error("failed with $auth")
                return (status, "rejected $auth")
            end
            client = PopNowClient("fixture-send"; transport = mock)
            err = try
                create_task(client, "test", Dict(); idempotency_key = "fixed")
            catch e
                e
            end
            @test err isa PopNowError
            @test err.status_code === (status == 0 ? nothing : status)
            @test !occursin("fixture-send", sprint(showerror, err))
            @test calls[] == 1
        end
    end

    @testset "Expired polling budget never issues a request" begin
        calls = Ref(0)
        client = PopNowClient("fixture-poll"; base_url = "http://127.0.0.1:8000/",
                              transport = (args...) -> (calls[] += 1))
        @test_throws PopNowTimeoutError wait_for_task(client, "task"; timeout = 0)
        @test calls[] == 0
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
