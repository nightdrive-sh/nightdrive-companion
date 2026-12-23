#!/usr/bin/env python3
"""tools/places-computer.py PORT HUB_URL — a test computer for tools/places-sim.sh (Nightdrive #5791): Companion's demo
whose /api/places is the real thing, not the demo's: Nightdrive's own places, reminders, signal bus and Hub client, in a
throwaway home joined to the test Hub, so "remind me when I come home" goes the whole way. Runs on Linux (the bus and
the commands are its), from Nightdrive's tree at $NIGHTDRIVE_DOTFILES. Nothing reaches this desktop: the home, the
runtime dir and the commands a reminder runs (banner, timers) are the test's own, as in Nightdrive's rulescase.py.

    GET  /mock/state    {said: [what the app sent to /api/places], came: [the open reminders' texts], phones: what the computer
                        knows of them, left: {place: arrive | leave} waiting on the Hub}
    POST /mock/remind   {text}: a reminder for arriving home
    POST /mock/down     {down}: true: /api/places doesn't answer, the connection closed, as with the computer off
    POST /mock/sync     the computer back: its Hub client's sync, which does the crossings left there

An arrival counts after $PLACES_AWAY seconds away (20) and not Nightdrive's 10 minutes, whose own tests have those.
"""
import atexit
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer

AWAY = int(os.environ.get("PLACES_AWAY") or 20)


def short_away(source):
    """A copy of Nightdrive's tree whose arrivals count after AWAY: the Hub client's sync runs `places` by itself, so the
    constant is changed where every way in reads it. Only config is copied, the rest are links."""
    root = tempfile.mkdtemp(prefix="places-computer-")
    for name in os.listdir(source):
        if name not in ("config", ".git"):
            os.symlink(os.path.join(source, name), os.path.join(root, name))
    shutil.copytree(os.path.join(source, "config"), os.path.join(root, "config"), symlinks=True,
                    ignore=shutil.ignore_patterns("__pycache__"))
    path = os.path.join(root, "config/hypr/scripts/place_phone.py")
    with open(path) as f:
        text, n = re.subn(r"(?m)^AWAY = .*$", f"AWAY = {AWAY}", f.read())
    if n != 1:
        sys.exit("places-computer: place_phone.py has no AWAY to shorten")
    with open(path, "w") as f:
        f.write(text)
    return root


NIGHTDRIVE = short_away(os.path.realpath(os.environ["NIGHTDRIVE_DOTFILES"]))
atexit.register(shutil.rmtree, NIGHTDRIVE, True)
PLACES = os.path.join(NIGHTDRIVE, "config/hypr/scripts/places")
sys.path[1:1] = [os.path.join(NIGHTDRIVE, "config/hub/rules"), os.path.join(NIGHTDRIVE, "config/signals")]
import testbus  # noqa: E402
from rulescase import FAKES, Computer  # noqa: E402

# Companion has a server.py and a devices.py too: its own from here on
for name in ("server", "devices"):
    sys.modules.pop(name, None)
sys.path.insert(0, os.path.join(NIGHTDRIVE, "config/companion/lib"))
import placesapi  # noqa: E402
import server  # noqa: E402


class Home:
    """The throwaway computer: its home, its bus and its Hub"""

    def __init__(self, hub):
        self.hub = hub
        self.computer = Computer("laptop", hub)
        # The bus's commands are the real ones here: rulescase's stand-in for `signals` only notes what it is told
        os.remove(os.path.join(self.computer.home, "bin/signals"))
        self.bus = testbus.Bus()
        self.env = self.computer.env
        for k in ("NIGHTDRIVE_SIGNALS", "WAYLAND_DISPLAY", "DISPLAY", "DBUS_SESSION_BUS_ADDRESS", "HYPRLAND_INSTANCE_SIGNATURE"):
            self.env.pop(k, None)
        self.env.update(XDG_RUNTIME_DIR=self.bus.root, NIGHTDRIVE_RULES_DIRECT="1", NIGHTDRIVE_RULES_NOTIFY="true")
        self.bus.env = self.env
        self.bus.start()
        code, _, err = self.places(["add", "home", "Test network"])     # a place by its Wi-Fi: no circle until the app sets it
        if code:
            raise SystemExit(f"places-computer: {err}")

    def places(self, args, given=None):
        p = subprocess.run([PLACES, *args], input=json.dumps(given or {}), text=True,
                           capture_output=True, timeout=15, env=self.env)
        return p.returncode, p.stdout, p.stderr

    def on_hub(self):
        """What the phones have left on the Hub and the computer hasn't done yet"""
        def ask(path):
            with urllib.request.urlopen(f"{self.hub}/v1/c/remind/{path}", timeout=5) as r:
                return json.load(r)
        out = {}
        try:
            for c in ask("changes?since=0")["changes"]:
                if c["path"].startswith("places/") and not c["deleted"]:
                    out.update({n: v["event"] for n, v in ask("files/" + c["path"])["places"].items()})
        except urllib.error.HTTPError as e:
            if e.code != 404:       # no such collection yet, or taken away just now
                raise
        return out

    def state(self):
        try:
            with open(os.path.join(self.computer.home, ".local/state/nightdrive/places-seen.json")) as f:
                seen = json.load(f)
        except OSError:
            seen = {}
        came = self.computer.remind("open", "--json")["reminders"]
        return {"came": [r["message"] for r in came], "phones": seen.get("phones") or {}, "left": self.on_hub()}

    def close(self):
        self.bus.stop()
        self.computer.close()


def main():
    port, hub = int(sys.argv[1]), sys.argv[2]
    if set(FAKES) < {"systemd-run", "qs", "notify-send"}:
        sys.exit("places-computer: rulescase.py no longer stands in for the desktop's commands")
    home = Home(hub)
    said, down, lock = [], threading.Event(), threading.Lock()

    class Handler(server.Handler):
        def _off(self):
            self.close_connection = True
            self.connection.shutdown(socket.SHUT_RDWR)

        def _json(self):
            return json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or b"{}")

        def do_GET(self):
            path = self.path.split("?")[0]
            if path == "/mock/state":
                with lock:
                    return self._send(200, {"said": list(said), **home.state()})
            if path == "/api/places" and down.is_set():
                return self._off()
            return super().do_GET()

        def do_POST(self):
            path = self.path.split("?")[0]
            if path == "/mock/remind":
                home.computer.remind("arrive", "home", self._json()["text"])
                return self._send(200, {"ok": True})
            if path == "/mock/down":
                (down.set if self._json()["down"] else down.clear)()
                return self._send(200, {"ok": True})
            if path == "/mock/sync":
                r = home.computer.only()
                print("places-computer: the Hub's sync:", r, flush=True)
                return self._send(200, {"ok": True})
            if path.startswith("/api/places/") and down.is_set():
                return self._off()
            return super().do_POST()

    def run(args, given=None):
        code, out, err = home.places(args, given)
        if args != ["phone", "list"]:
            with lock:
                said.append({"args": args, "given": given, "code": code})
            print("places-computer:", " ".join(args), json.dumps(given), "→", code, (out or err).strip(), flush=True)
        return code, out, err

    state = server.State(True)
    state.places = placesapi.Places(run=run)
    server.Handler.state = state
    server.Handler.port = port
    threading.Thread(target=state.loop, daemon=True).start()
    httpd = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    httpd.daemon_threads = True
    print(f"places-computer: http://127.0.0.1:{port}", flush=True)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        home.close()


if __name__ == "__main__":
    import signal
    signal.signal(signal.SIGTERM, lambda *_: (_ for _ in ()).throw(KeyboardInterrupt()))
    main()
