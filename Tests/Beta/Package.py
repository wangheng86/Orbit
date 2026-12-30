"""Offline MCP checks for the bridge inside an extracted release bundle."""

import json
import pathlib
import plistlib
import subprocess
import sys

app = pathlib.Path(sys.argv[1]).resolve()
bridge = app / "Contents/MacOS/orbit-cli"
subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
assert info["CFBundleIdentifier"] == "local.orbit.diskprototype.alpha"
assert info["CFBundleVersion"] == "39"
assert info["CFBundleShortVersionString"] == "2.0.0"
assert info["LSMinimumSystemVersion"] == "26.0"
version = subprocess.check_output([bridge, "--version"], text=True).strip()
assert version == "Orbit 2.0.0-beta.9"
requests = [
    ("tools/list", {}),
    ("initialize", {"protocolVersion": "2025-11-25"}),
    ("tools/list", {}),
]
for action in ["delete", "trash", "execute", "select", "adopt"]:
    requests.append(("tools/call", {"name": "orbit_" + action, "arguments": {}}))
raw = "".join(
    json.dumps(dict(jsonrpc="2.0", id=i, method=m, params=p)) + "\n"
    for i, (m, p) in enumerate(requests)
)
lines = subprocess.check_output(
    [bridge, "mcp", "serve"], input=raw, text=True, timeout=10
)
responses = [json.loads(line) for line in lines.splitlines()]
assert [r["id"] for r in responses] == list(range(len(requests)))
assert responses[0]["error"]["code"] == -32002
assert responses[1]["result"]["serverInfo"]["version"] == version.split()[1]
tools = responses[2]["result"]["tools"]
assert len(tools) == 19 and all(
    t["inputSchema"]["additionalProperties"] is False for t in tools
)
assert all(r["error"]["code"] == -32602 for r in responses[3:])
print(version, "PASS signed package, MCP handshake, 19 tools and rejected actions")
