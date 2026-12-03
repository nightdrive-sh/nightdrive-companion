#!/usr/bin/env python3
"""tools/desktop-computer.py PORT — a test computer for tools/desktop-sim.sh (Nightdrive #4363): Companion's demo with
the VNC side of Nightdrive #3185's contract added, until Companion has its own (#4362). The screen it hands out is a
test wayvnc elsewhere (a Nightdrive sandbox's, `nightdrive sandbox vnc` with relax_encryption), from the environment:

    DESKTOP_VNC_HOST, DESKTOP_VNC_PORT, DESKTOP_VNC_USER, DESKTOP_VNC_PASSWORD

    POST /api/vnc/start {output?}   {host, port, username, password, output, outputs}: two outputs, both that wayvnc
    POST /api/vnc/stop  {}          {ok}
    GET  /mock/calls                {"calls": [...]}: the starts and stops the app made, in order

Run from Companion's lib/ (it imports its server):
    cd ../nightdrive-companion-web/lib && python3 .../desktop-computer.py 18766
"""
import json
import os
import sys
import threading
from http.server import ThreadingHTTPServer

sys.path.insert(0, os.getcwd())
import server   # noqa: E402  Companion's, from the current directory (its lib/)

OUTPUTS = [{"name": "WAYLAND-1", "label": "Built-in", "width": 1512, "height": 982},
           {"name": "DP-1", "label": "Studio Display", "width": 2560, "height": 1440}]
CALLS = []
LOCK = threading.Lock()


class DesktopHandler(server.Handler):
    def _body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return json.loads(self.rfile.read(n) or b"null") if n else None

    def do_GET(self):
        if self.path.split("?")[0] == "/mock/calls":
            with LOCK:
                return self._send(200, {"calls": list(CALLS)})
        return super().do_GET()

    def do_POST(self):
        path = self.path.split("?")[0]
        if path not in ("/api/vnc/start", "/api/vnc/stop"):
            return super().do_POST()
        if self.headers.get("X-Companion") != "1":
            return self._send(403, {"error": "Missing X-Companion header"})
        body = self._body() or {}
        with LOCK:
            CALLS.append({"path": path, "body": body})
        print(f"desktop-computer: {path} {body}", flush=True)
        if path == "/api/vnc/stop":
            return self._send(200, {"ok": True})
        output = body.get("output") or OUTPUTS[0]["name"]
        if output not in [o["name"] for o in OUTPUTS]:
            return self._send(400, {"error": f"No screen called {output}"})
        return self._send(200, {"host": os.environ["DESKTOP_VNC_HOST"], "port": int(os.environ["DESKTOP_VNC_PORT"]),
                                "username": os.environ.get("DESKTOP_VNC_USER", ""),
                                "password": os.environ["DESKTOP_VNC_PASSWORD"],
                                "output": output, "outputs": OUTPUTS})


def main():
    port = int(sys.argv[1])
    # server.serve(port, True) with this handler: the demo's state, its loop, its Host check
    state = server.State(True)
    server.Handler.state = state
    threading.Thread(target=state.loop, daemon=True).start()
    server.Handler.port = port
    httpd = ThreadingHTTPServer(("127.0.0.1", port), DesktopHandler)
    httpd.daemon_threads = True
    print(f"desktop-computer: http://127.0.0.1:{port} (demo + vnc)", flush=True)
    httpd.serve_forever()


if __name__ == "__main__":
    main()
