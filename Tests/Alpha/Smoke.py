import json
import os
import pathlib
import subprocess
import threading
import tempfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Echo(BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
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
    env = dict(os.environ, ORBIT_TEST_MCP=str(root / "Tests/Alpha/MCP.py"))
    env.setdefault("ORBIT_TEST_URL", "http://127.0.0.1:%d/v1" % server.server_port)
    with tempfile.TemporaryDirectory(dir="/private/tmp") as location:
        install = pathlib.Path(location) / "Orbit Alpha.app"
        subprocess.run(
            ["ditto", root / ".build/orbit-alpha/Orbit Alpha.app", install], check=True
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
