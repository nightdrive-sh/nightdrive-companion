#!/usr/bin/env python3
"""tools/push-computer.py PORT — a test computer for tools/push-sim.sh (Nightdrive #4360): Companion's demo with the
push side of Nightdrive #2894's contract added, until Companion has its own (#4361).

    GET    /api/push              {"vapid": KEY}: the computer's VAPID public key, made at start
    POST   /api/push/subscribe    {endpoint, p256dh, auth, device, name}: kept per device
    DELETE /api/push/subscribe    {device}
    GET    /mock/subs             {"subs": [...]}: what the app subscribed
    POST   /mock/send             {title, body, app, task?, open?}: encrypted (RFC 8291, aes128gcm) for each
                                  subscription and posted to its endpoint with a VAPID signature (RFC 8292)
    POST   /mock/hand             {title, body, app, remind?, task?}: encrypted for each subscription as /mock/send, but
                                  handed to the simulator ($PUSH_SIM) with simctl as the extension would leave it,
                                  with the reminder's category (Nightdrive #4498): the simulator doesn't run the
                                  notification extension for a simctl push, which sets it on a phone. With `forged`
                                  ({task?, remind?}) it also carries a `notice` of that in the clear, as somebody
                                  else's push could: a tap or a button must go by the encrypted one (#5772)
    POST   /api/remind/off-…      no answer, the connection closed: a computer that is off, for a press that then goes
                                  through the Hub (Nightdrive #5734)

Run from Companion's lib/ (it imports its server), with python3-cryptography:
    cd ../nightdrive-companion-web/lib && uv run --with cryptography python3 .../push-computer.py 18765
"""
import base64
import json
import os
import socket
import struct
import subprocess
import sys
import threading
import time
import urllib.parse
import urllib.request
from http.server import ThreadingHTTPServer

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.hmac import HMAC

sys.path.insert(0, os.getcwd())
import server   # noqa: E402  Companion's, from the current directory (its lib/)

VAPID = ec.generate_private_key(ec.SECP256R1())
SUBS = {}       # device → subscription
LOCK = threading.Lock()


def b64u(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def unb64u(s):
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def point(key):
    return key.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)


def hkdf(salt, ikm, info, n):
    """HKDF-SHA256, extract then one expand block (n ≤ 32)"""
    h = HMAC(salt, hashes.SHA256())
    h.update(ikm)
    prk = h.finalize()
    h = HMAC(prk, hashes.SHA256())
    h.update(info + b"\x01")
    return h.finalize()[:n]


def encrypt(payload, p256dh, auth):
    """RFC 8291: one aes128gcm record for the subscription's keys"""
    ua_pub, secret = unb64u(p256dh), unb64u(auth)
    ua = ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), ua_pub)
    eph = ec.generate_private_key(ec.SECP256R1())
    as_pub = point(eph)
    ikm = hkdf(secret, eph.exchange(ec.ECDH(), ua), b"WebPush: info\x00" + ua_pub + as_pub, 32)
    salt = os.urandom(16)
    cek = hkdf(salt, ikm, b"Content-Encoding: aes128gcm\x00", 16)
    nonce = hkdf(salt, ikm, b"Content-Encoding: nonce\x00", 12)
    body = AESGCM(cek).encrypt(nonce, payload + b"\x02", None)
    return salt + struct.pack("!IB", 4096, len(as_pub)) + as_pub + body


def vapid_auth(endpoint):
    """RFC 8292: a JWT for the push service's origin, signed with the computer's key"""
    u = urllib.parse.urlsplit(endpoint)
    head = b64u(json.dumps({"typ": "JWT", "alg": "ES256"}).encode())
    claims = b64u(json.dumps({"aud": f"{u.scheme}://{u.netloc}", "exp": int(time.time()) + 3600,
                              "sub": "mailto:test@example.com"}).encode())
    signing = f"{head}.{claims}".encode()
    r, s = decode_dss_signature(VAPID.sign(signing, ec.ECDSA(hashes.SHA256())))
    return f"vapid t={signing.decode()}.{b64u(r.to_bytes(32, 'big') + s.to_bytes(32, 'big'))}, k={b64u(point(VAPID))}"


def send(message):
    """Each subscription's answer from its endpoint: the relay's status"""
    out = []
    with LOCK:
        subs = list(SUBS.values())
    for sub in subs:
        req = urllib.request.Request(sub["endpoint"], method="POST",
                                     data=encrypt(json.dumps(message).encode(), sub["p256dh"], sub["auth"]),
                                     headers={"Content-Encoding": "aes128gcm", "TTL": "3600", "Urgency": "high",
                                              "Authorization": vapid_auth(sub["endpoint"])})
        try:
            with urllib.request.urlopen(req, timeout=10) as r:
                out.append(r.status)
        except urllib.error.HTTPError as e:
            out.append(f"{e.code} {e.read().decode(errors='replace')}")
        except OSError as e:
            out.append(str(e))
    print(f"push-computer: sent {message.get('title')!r}: {out}", flush=True)
    return out


def hand(message):
    """/mock/hand: the relay's APNs payload (Ferry's relay/src/Relay.php) plus the category the extension sets"""
    forged = message.pop("forged", None)
    with LOCK:
        subs = list(SUBS.values())
    out = []
    for sub in subs:
        address = urllib.parse.urlparse(sub["endpoint"]).path.rstrip("/").rsplit("/", 1)[-1]
        payload = {"aps": {"alert": {"title": message.get("title", ""), "body": message.get("body", "")},
                           "mutable-content": 1, "sound": "default"},
                   "a": address,
                   "m": base64.b64encode(encrypt(json.dumps(message).encode(), sub["p256dh"], sub["auth"])).decode()}
        if message.get("remind"):
            payload["aps"]["category"] = "remind"
        if forged:
            payload["notice"] = {"address": address, **forged}
        p = subprocess.run(["xcrun", "simctl", "push", os.environ["PUSH_SIM"], "sh.nightdrive.app", "-"],
                           input=json.dumps(payload).encode(), capture_output=True)
        out.append(p.returncode)
        if p.returncode:
            print(f"push-computer: simctl: {p.stderr.decode(errors='replace').strip()}", flush=True)
    print(f"push-computer: handed {message.get('body')!r} to the simulator: {out}", flush=True)
    return out


class PushHandler(server.Handler):
    def _body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return json.loads(self.rfile.read(n) or b"null") if n else None

    def do_GET(self):
        path = self.path.split("?")[0]
        if path == "/api/push":
            return self._send(200, {"vapid": b64u(point(VAPID))})
        if path == "/mock/subs":
            with LOCK:
                return self._send(200, {"subs": list(SUBS.values())})
        return super().do_GET()

    def do_POST(self):
        path = self.path.split("?")[0]
        if path == "/mock/send":
            return self._send(200, {"sent": send(self._body())})
        if path.startswith("/api/remind/off-"):
            print(f"push-computer: not answering {path}", flush=True)
            self.close_connection = True
            return self.connection.shutdown(socket.SHUT_RDWR)
        if path == "/mock/hand":
            return self._send(200, {"sent": hand(self._body())})
        if path == "/api/push/subscribe":
            if self.headers.get("X-Companion") != "1":
                return self._send(403, {"error": "Missing X-Companion header"})
            sub = self._body()
            if not all(isinstance(sub.get(k), str) and sub[k] for k in ("endpoint", "p256dh", "auth", "device")):
                return self._send(400, {"error": "endpoint, p256dh, auth and device"})
            with LOCK:
                SUBS[sub["device"]] = sub
            print(f"push-computer: subscribed {sub['name']} {sub['device']} at {sub['endpoint']}", flush=True)
            return self._send(200, {"ok": True})
        return super().do_POST()

    def do_DELETE(self):
        if self.path.split("?")[0] != "/api/push/subscribe":
            return self._send(404, {"error": "No such request"})
        if self.headers.get("X-Companion") != "1":
            return self._send(403, {"error": "Missing X-Companion header"})
        device = (self._body() or {}).get("device")
        with LOCK:
            SUBS.pop(device, None)
        print(f"push-computer: unsubscribed {device}", flush=True)
        return self._send(200, {"ok": True})


def main():
    port = int(sys.argv[1])
    # server.serve(port, True) with this handler: the demo's state, its loop, its Host check
    state = server.State(True)
    server.Handler.state = state
    threading.Thread(target=state.loop, daemon=True).start()
    server.Handler.port = port
    httpd = ThreadingHTTPServer(("127.0.0.1", port), PushHandler)
    httpd.daemon_threads = True
    print(f"push-computer: http://127.0.0.1:{port} (demo + push)", flush=True)
    httpd.serve_forever()


if __name__ == "__main__":
    main()
