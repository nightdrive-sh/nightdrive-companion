#!/usr/bin/env python3
"""tools/hub-ask-demo.py COMPANION_LIB PORT: a stand-in for the Hub's Ask Claude (Nightdrive's config/hub/ask/server.py,
#4421) for tools/ask-sim.sh (#4422): its requests (GET /api/ask/state with "hub": true, GET /api/ask, POST /api/ask and
/api/ask/cancel) answered by Companion's demo Ask Claude (lib/ask_demo.py: a request answered by itself a moment
later), over plain http on 127.0.0.1, without tailscale serve's login. Each request is printed, so the test can tell
the page's requests reached it."""
import http.server
import json
import sys
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, sys.argv[1])
import ask  # noqa: E402
import ask_demo  # noqa: E402

DEMO = ask_demo.Demo()


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        print("%s %s" % (self.command, self.path), flush=True)

    def send(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def parts(self):
        u = urlsplit(self.path)
        p = [x for x in u.path.split("/") if x]
        return (p[2:] if p[:2] == ["api", "ask"] else None), parse_qs(u.query)

    def do_GET(self):
        parts, query = self.parts()
        if parts is None:
            return self.send(404, {"error": "Not found"})
        if parts == ["state"]:
            return self.send(200, {"ask": DEMO.state(), "hub": True, "limit": {"used": 0, "max": 30}})
        self.send(*DEMO.get(parts, query))

    def do_POST(self):
        parts, _ = self.parts()
        if parts is None:
            return self.send(404, {"error": "No such request"})
        if self.headers.get("X-Companion") != "1":
            return self.send(403, {"error": "X-Companion: 1 is needed"})
        n = int(self.headers.get("Content-Length") or 0)
        try:
            body = json.loads(self.rfile.read(n) or b"{}")
        except ValueError:
            return self.send(400, {"error": "Not JSON"})
        self.send(*DEMO.post(parts, body))


if __name__ == "__main__":
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[2])), Handler)
    print("hub-ask demo on 127.0.0.1:%s" % sys.argv[2], flush=True)
    srv.serve_forever()
