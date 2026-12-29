import json
import os
import pathlib
import subprocess
import threading
import time
import tempfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Echo(BaseHTTPRequestHandler):
    def do_POST(self):
        raw = self.rfile.read(int(self.headers["Content-Length"]))
        if self.headers.get("Content-Encoding") == "zstd":
            raw = subprocess.check_output(["zstd", "-qd"], input=raw)
        body = json.loads(raw)
        if (
            self.path.endswith("/responses")
            or self.path.startswith("/v1/messages")
            or body.get("model") in ["fixture", "default-model"]
        ):
            assert "OrbitDemo" not in str(body)
            offered = body.get("tools") or []
            for part in body.get("input", []):
                if isinstance(part, dict) and part.get("type") == "additional_tools":
                    assert not part.get("tools")
            web = (
                "原生搜索样本" in str(body)
                or "拒绝意外工具样本" in str(body)
                or ("工具联测" in str(body) and "本轮查询已结束" not in str(body))
            )
            if web:
                ids = [t.get("function", t).get("name", t.get("type")) for t in offered]
                print("OFFERED", body.get("model"), ids, flush=True)
                if self.path.endswith("/responses"):
                    assert sorted(ids) == ["message_user", "web_search"]
                    assert next(t for t in offered if t["type"] == "web_search")[
                        "external_web_access"
                    ]
                    assert [f["name"] for t in offered for f in t.get("tools", [])] == [
                        "request_user_input"
                    ]
                else:
                    assert ids == (
                        ["web_search"] if body["model"] == "fixture" else ["WebSearch"]
                    )
            else:
                assert not offered
            answer = "ok"
            if "工具联测" in str(body):
                if "本轮查询已结束" in str(body):
                    assert "当前扫描总字节" in str(body)
                    answer = "已收到扫描结果"
                else:
                    answer = 'ORBIT_QUERY {"scan":"largest"}'
            if "禁用测试" in str(body):
                answer = 'ORBIT_QUERY {"web":"Xcode DerivedData"}'
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            if self.path.endswith("/responses"):
                if web or "工具联测" in str(body):
                    assert body["model"] == (
                        "gpt-6.3-astra"
                        if "原生搜索样本 Astra" in str(body)
                        else "gpt-6.2-sol"
                    )
                elif "模型切换样本" in str(body):
                    assert body["model"] == "gpt-6.2-astra"
                    assert body["reasoning"]["effort"] == "high"
                else:
                    assert body["model"] == "gpt-5"
                first = "首轮样本" in str(body) and "追问样本" not in str(body)
                if "追问样本" in str(body):
                    assert "首轮样本" in str(body) and "助手：首段正在显示" in str(body)
                item = dict(
                    type="message",
                    id="msg_123",
                    role="assistant",
                    content=[
                        dict(
                            type="output_text",
                            text="## 归属待核实\n- **根据**扩展名 `.disk`，只能判断它可能是磁盘映像。\n- 请在 Finder 中查看「显示简介」。"
                            if "请说明依据" in str(body)
                            else answer,
                        )
                    ],
                )
                if first:
                    item["content"][0]["text"] = "首段正在显示，完整回答。"
                events = [
                    dict(type="response.created", response=dict(id="r1")),
                    dict(type="response.output_item.done", item=item, output_index=0),
                    dict(
                        type="response.completed",
                        response=dict(id="r1", status="completed", output=[item]),
                    ),
                ]
                if "拒绝意外工具样本" in str(
                    body
                ) and "function_call_output" not in str(body):
                    # A search-enabled session must not accept a different local capability.
                    item2 = dict(
                        type="function_call",
                        id="fc_12",
                        name="request_user_input",
                        namespace="message_user",
                        call_id="call_12",
                        arguments=json.dumps(
                            dict(
                                questions=[
                                    dict(
                                        header="Test",
                                        id="test",
                                        question="Test?",
                                        options=[
                                            dict(label="A", description="A"),
                                            dict(label="B", description="B"),
                                        ],
                                    )
                                ]
                            )
                        ),
                    )
                    events[1] = dict(
                        type="response.output_item.done", item=item2, output_index=0
                    )
                if "原生搜索样本" in str(body):
                    event = dict(
                        type="web_search_call",
                        id="ws_123",
                        status="completed",
                        action=dict(type="search", query="Apple Xcode"),
                    )
                    events[1:1] = [
                        dict(
                            type="response.output_item.done", item=event, output_index=0
                        )
                    ]
                if first:
                    events[1:1] = [
                        dict(
                            type="response.output_item.added",
                            output_index=0,
                            item=dict(item, content=[]),
                        ),
                        dict(
                            type="response.output_text.delta",
                            item_id="msg_123",
                            output_index=0,
                            content_index=0,
                            delta="首段正在显示",
                        ),
                        dict(
                            type="response.output_text.delta",
                            item_id="msg_123",
                            output_index=0,
                            content_index=0,
                            delta="，完整回答。",
                        ),
                    ]
            elif self.path.startswith("/v1/messages"):
                events = [
                    dict(
                        type="message_start",
                        message=dict(
                            id="msg_test",
                            type="message",
                            role="assistant",
                            model=body["model"],
                            content=[],
                            usage=dict(input_tokens=2, output_tokens=0),
                        ),
                    ),
                    dict(
                        type="content_block_start",
                        index=0,
                        content_block=dict(type="text", text=""),
                    ),
                    dict(
                        type="content_block_delta",
                        index=0,
                        delta=dict(type="text_delta", text=answer),
                    ),
                    dict(type="content_block_stop", index=0),
                    dict(
                        type="message_delta",
                        delta=dict(stop_reason="end_turn"),
                        usage=dict(output_tokens=1),
                    ),
                    dict(type="message_stop"),
                ]
            else:
                events = [
                    dict(
                        choices=[
                            dict(
                                index=0,
                                delta=dict(role="assistant", content=answer),
                                finish_reason=None,
                            )
                        ]
                    ),
                    dict(choices=[dict(index=0, delta={}, finish_reason="stop")]),
                ]
            for e in events:
                self.wfile.write(
                    (
                        ("event: " + e["type"] + "\n" if "type" in e else "")
                        + "data: "
                        + json.dumps(e)
                        + "\n\n"
                    ).encode()
                )
                if e.get("delta") == "首段正在显示":
                    self.wfile.flush()
                    time.sleep(0.65)
            if not "type" in events[0]:
                self.wfile.write(b"data: [DONE]\n\n")
            return
        assert self.path == "/v1/chat/completions"
        assert "tools" not in body and "OrbitDemo" not in str(body)
        assert body["messages"][0]["content"].endswith("是什么？")
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        for value in [".disk ", "may be a disk image."]:
            chunk = {"choices": [{"delta": {"content": value}}]}
            self.wfile.write(("data: " + json.dumps(chunk) + "\n\n").encode())
        self.wfile.write(b"data: [DONE]\n\n")


root = pathlib.Path(__file__).resolve().parents[2]
cwd = root / ".build/alpha"
cwd.mkdir(exist_ok=True, parents=True)
with ThreadingHTTPServer(("127.0.0.1", 0), Echo) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    env = dict(
        os.environ,
        ORBIT_CLIENTS=str(root / "Tests/Beta/Clients.py"),
        ORBIT_TEST_MCP=str(root / "Tests/Alpha/MCP.py"),
    )
    env.setdefault("ORBIT_TEST_URL", "http://127.0.0.1:%d/v1" % server.server_port)
    with tempfile.TemporaryDirectory(dir="/private/tmp") as location:
        if env.get("ORBIT_TEST_NATIVE") == "1":
            if env.get("ORBIT_TEST_BUDDY"):
                env["PATH"] = env["ORBIT_TEST_BUDDY"] + ":" + env["PATH"]
            env["ORBIT_NATIVE_FIXTURE"] = location
            env["CODEX_HOME"] = location + "/registration"
            pathlib.Path(env["CODEX_HOME"]).mkdir()
        url = "http://127.0.0.1:%d" % server.server_port

        here = pathlib.Path(location)
        (here / ".codex").mkdir()
        (here / ".codex/installation_id").write_text(
            "00000000-0000-4000-8000-000000000001"
        )
        (here / ".codex/config.toml").write_text(
            f'sandbox_mode="danger-full-access"\napproval_policy="never"\nmodel="gpt-5"\nmodel_provider="stub"\n[model_providers.stub]\nname="Stub"\nbase_url="{url}/v1"\nwire_api="responses"\n'
        )
        (here / ".dsh").mkdir()
        (here / ".dsh/test.json").write_text(
            json.dumps(
                [
                    dict(
                        id="llm-pi-ai",
                        config=dict(
                            providers=dict(
                                orbit=dict(
                                    api="openai-completions",
                                    baseURL=url + "/v1",
                                    apiKeyEnv="TEST_KEY",
                                    models=[
                                        dict(
                                            id="fixture",
                                            name="Orbit",
                                            contextWindow=32000,
                                            maxTokens=4096,
                                        )
                                    ],
                                )
                            )
                        ),
                    ),
                    dict(id="acp", config=dict(provider="orbit", model="fixture")),
                ]
            )
        )
        install = pathlib.Path(location) / "Orbit Beta.app"
        subprocess.run(
            ["ditto", root / ".build/orbit-beta/Orbit Beta.app", install], check=True
        )
        result = subprocess.run(
            [install / "Contents/MacOS/Orbit", "--alpha-check"],
            cwd=cwd,
            env=env,
            check=False,
            stdout=subprocess.PIPE,
            text=True,
            timeout=1000,
        )
    print(result.stdout)
    assert result.returncode == 0 and "PASS all" in result.stdout
