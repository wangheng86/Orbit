"""Optional live Codex App Server + MCP Python SDK against a synthetic signed host."""

import asyncio
import json
import os
import pathlib
import queue
import subprocess
import sys
import tempfile
import threading
import time

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

bridge, codex = sys.argv[1:]
tools = {
    "orbit_" + n
    for n in "status request_access summary children item context selection find recent scan job cancel present annotate clear_marks disconnect propose proposal_status withdraw".split()
}


async def sdk(token):
    async with stdio_client(
        StdioServerParameters(command=bridge, args=["mcp", "serve"])
    ) as (r, w):
        async with ClientSession(r, w) as client:
            await client.initialize()
            assert {x.name for x in (await client.list_tools()).tools} == tools

            async def call(tool, **kw):
                reply = await client.call_tool("orbit_" + tool, kw)
                return json.loads(reply.content[0].text)

            assert (await call("summary"))["error"] == "ACCESS_REQUIRED"
            time.sleep(1.2)
            assert (await call("request_access"))["authorized"]
            assert (await call("item", node=token))["error"] == "OUT_OF_SCOPE"
            assert (await call("summary"))["count"] == 12
            assert (await call("disconnect"))["disconnected"]
            print("PASS SDK, scope isolation and disconnect")


with tempfile.TemporaryDirectory(dir="/private/tmp") as d:
    cfg = pathlib.Path(d) / "config.toml"
    cfg.write_text(
        "[mcp_servers.orbit]\ncommand = "
        + json.dumps(bridge, ensure_ascii=False)
        + '\nargs = ["mcp","serve"]\n'
    )
    env = dict(PATH="/usr/bin:/bin", HOME=d, CODEX_HOME=d, TMPDIR=d)
    p = subprocess.Popen(
        [codex, "app-server", "--listen", "stdio://"],
        env=env,
        cwd=d,
        stdin=-1,
        stdout=-1,
        stderr=subprocess.DEVNULL,
        text=True,
    )
    lines = queue.Queue()

    def reader():
        for line in p.stdout:
            lines.put(json.loads(line))

    threading.Thread(target=reader, daemon=True).start()

    def send(i, method, **params):
        msg = dict(method=method, params=params)
        if i:
            msg["id"] = i
        p.stdin.write(json.dumps(msg) + "\n")
        p.stdin.flush()
        while i:
            reply = lines.get(timeout=12)
            if reply.get("id") == i:
                assert "result" in reply, str(reply.get("error"))[:250]
                return reply["result"]

    try:
        send(
            1,
            "initialize",
            clientInfo=dict(name="orbit", version="2.0"),
            capabilities=dict(experimentalApi=True),
        )
        send(None, "initialized")
        status = send(2, "mcpServerStatus/list")
        assert (
            set(next(r for r in status["data"] if r["name"] == "orbit")["tools"])
            == tools
        )
        print("PASS Codex discovery", len(tools), flush=True)
        tid = send(
            3,
            "thread/start",
            ephemeral=True,
            cwd=d,
            sandbox="read-only",
            approvalPolicy="never",
        )["thread"]["id"]

        def call(i, tool, **args):
            reply = send(
                i,
                "mcpServer/tool/call",
                server="orbit",
                threadId=tid,
                tool="orbit_" + tool,
                arguments=args,
            )
            return json.loads(reply["content"][0]["text"])

        assert not call(4, "status")["authorized"]
        assert call(5, "request_access")["authorized"]
        page = call(6, "children", limit=1)
        assert "name" not in page["items"][0]
        assert len(call(7, "children", cursor=page["cursor"])["items"]) == 11
        print("PASS Codex access, pagination", flush=True)
        asyncio.run(sdk(page["items"][0]["node"]))
        assert call(8, "summary")["count"] == 12
        assert call(9, "disconnect")["disconnected"]
        print("PASS independent Codex connection")
    finally:
        p.stdin.close()
        p.terminate()
        p.wait(timeout=8)
