"""Drive the signed test helper over stdio; consent happens in the debug test host."""

import json
import uuid
import subprocess
import sys
import pathlib
import time

p = subprocess.Popen(
    [sys.argv[1], "mcp", "serve"],
    stdin=subprocess.PIPE,
    stdout=subprocess.PIPE,
    text=True,
)
seq = 0


def rpc(method, **params):
    global seq
    seq += 1
    p.stdin.write(
        json.dumps(dict(jsonrpc="2.0", id=seq, method=method, params=params)) + "\n"
    )
    p.stdin.flush()
    value = json.loads(p.stdout.readline())
    assert value["id"] == seq
    return value


def call(name, **kwargs):
    result = rpc("tools/call", name="orbit_" + name, arguments=kwargs)
    assert "result" in result, result
    return json.loads(result["result"]["content"][0]["text"])


def poll(job):
    for i in range(100):
        result = call("job", jobID=job["jobID"])
        if result.get("state") == "complete":
            return result
        time.sleep(0.03)
    raise RuntimeError("job timeout")


try:
    assert (
        rpc("initialize", protocolVersion="2025-06-18")["result"]["serverInfo"]["name"]
        == "orbit"
    )
    tools = rpc("tools/list")["result"]["tools"]
    assert all(
        not any(s in item["name"] for s in ["delete", "trash", "shell", "cleanup"])
        for item in tools
    )
    assert "error" in rpc("tools/call", name="orbit_delete", arguments={})
    assert "error" in rpc("tools/call", name="orbit_children", arguments={"path": "/"})
    assert call("summary")["error"] == "ACCESS_REQUIRED"
    grant = call("request_access")
    assert (
        grant["authorized"]
        and not grant["names"]
        and grant["display"]
        and grant["annotate"]
    ), grant
    assert call("summary")["count"] == 12
    page = call("children", limit=2)
    assert all("name" not in item for item in page["items"])
    items = page["items"] + call("children", cursor=page["cursor"])["items"]
    assert len(items) == 12
    assert call("find", query="demo")["error"] == "NAMES_REQUIRED"
    assert (
        call("item", node="00000000-0000-0000-0000-000000000000")["error"]
        == "OUT_OF_SCOPE"
    )
    job = poll(call("find", limit=2))
    assert job["items"][0]["bytes"] == 8192
    recent = poll(call("recent", mode="added", days=7, minimum=0))
    assert recent["items"][0]["bytes"] == 8192
    assert call("selection")["items"] == []
    rev = call("context")["revision"]
    mark = call("annotate", node=items[0]["node"], text="样例标注", revision=rev)
    assert call("present", revision=rev)["error"] == "STALE_VIEW"
    folder = next(i for i in items if i["kind"] == "folder")
    shown = call(
        "present", revision=mark["revision"], node=folder["node"], ranking="files"
    )
    assert call("context")["ranking"] == "files"
    assert call("item", node=folder["node"])["bytes"] == 4096
    assert call("present", revision=shown["revision"], mode="added", days=7, minimum=0)[
        "loading"
    ]
    for _ in range(100):
        ctx = call("context")
        if not ctx.get("loading"):
            break
        time.sleep(0.02)
    assert ctx["mode"] == "新增文件", ctx
    assert (
        call("present", revision=ctx["revision"], mode="all", ranking="level")[
            "loading"
        ]
        is False
    )
    call("present", revision=call("context")["revision"], node=folder["node"])
    pathlib.Path(sys.argv[2]).touch()
    for _ in range(100):
        ctx = call("context")
        if ctx["current"]["bytes"] == call("summary")["bytes"]:
            break
        time.sleep(0.02)
    assert (
        call("present", revision=ctx["revision"])["error"] == "PRESENTATION_NOT_GRANTED"
    )

    def proposal(node):
        return dict(
            requestID=str(uuid.uuid4()),
            node=node,
            reason="占用较大，建议核实来源",
            evidence="仅来自扫描统计",
            risk="可能影响应用运行，需人工核查",
        )

    assert grant["propose"]
    args = proposal(folder["node"])
    assert call("propose", **args)["error"] == "SELECTION_REQUIRED"
    for command in [
        "adopt",
        "check",
        "confirm",
        "trash",
        "remove",
        "execute",
        "delete",
    ]:
        assert "error" in rpc("tools/call", name="orbit_" + command, arguments={})
    for field in ["path", "checked", "action", "permanent", "confirm", "hold"]:
        assert "error" in rpc(
            "tools/call", name="orbit_propose", arguments={**args, field: True}
        )
    assert call("disconnect")["disconnected"]
    rpc("initialize", protocolVersion="2025-06-18")
    time.sleep(1.1)
    grant = call("request_access")
    assert grant["names"] and grant["propose"] and grant["results"], grant
    assert call("propose", **args)["error"] == "OUT_OF_SCOPE"
    nodes = {i["name"]: i["node"] for i in call("children")["items"]}
    withdrawn = call("propose", **proposal(nodes["item-9"]))
    assert call("withdraw", proposalID=withdrawn["proposalID"])["state"] == "closed"
    ids = []
    for key in ["subfolder", "OrbitDemo.disk", "item-0", "item-1", "item-2"]:
        request = proposal(nodes[key])
        value = call("propose", **request)
        assert value.get("state") == "pending", value
        assert call("propose", **request) == value
        assert (
            call("propose", **{**request, "risk": "different"})["error"]
            == "REQUEST_CONFLICT"
        )
        ids.append(value["proposalID"])
    assert (
        call("proposal_status", proposalID=str(uuid.uuid4()))["error"]
        == "UNKNOWN_PROPOSAL"
    )
    marker = pathlib.Path(sys.argv[2])
    marker.with_suffix(".review").touch()
    for _ in range(400):
        if marker.with_suffix(".busy").exists():
            break
        time.sleep(0.02)
    assert call("withdraw", proposalID=ids[1])["error"] == "UI_BUSY"
    assert call("scan")["error"] == "UI_BUSY"
    assert call("propose", **proposal(nodes["item-3"]))["error"] == "UI_BUSY"
    marker.with_suffix(".tested").touch()
    for _ in range(400):
        result = call("proposal_status", proposalID=ids[1])
        if "outcome" in result:
            break
        time.sleep(0.02)
    assert result == dict(
        proposalID=ids[1], state="closed", outcome="completed", refresh="complete"
    ), result
    assert call("proposal_status", proposalID=ids[2])["outcome"] == "not_completed"
    assert call("proposal_status", proposalID=ids[3])["error"] == "ACCESS_EXPIRED"
    assert call("summary")["error"] == "ACCESS_EXPIRED"
    assert call("disconnect")["disconnected"]
    print("PASS P5 permission, idempotency, freeze, scoped receipts")
    print(
        "PASS MCP, access, metadata, pages, async ranking, recent, highlight, stale view, disconnect"
    )
finally:
    p.stdin.close()
    p.wait(timeout=5)
