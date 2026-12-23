#!/usr/bin/env python3
"""tools/podcasts-feeds.py FOLDER — made-up podcasts for tools/podcasts-sim.sh (#5741): a web server on 127.0.0.1 with
one feed (/mill.xml), its cover and its episodes, which are FOLDER's sound files. It gives a file in pieces (Range), as
a podcast's host does and AVPlayer needs. Its first line is its address; each request is a line after it."""
import http.server
import re
import sys
import time
from email.utils import formatdate
from pathlib import Path

FOLDER = Path(sys.argv[1])
# (file, title, seconds, days old)
EPISODES = [("long.m4a", "The long one", 600, 1), ("short.m4a", "The short one", 12, 2), ("other.m4a", "The other one", 600, 3)]


def feed(base):
    items = "".join(
        '<item><title>%s</title><guid>%s</guid><pubDate>%s</pubDate><itunes:duration>%d</itunes:duration>'
        '<description>Made up.</description><enclosure url="%s/%s" type="audio/mp4"/></item>'
        % (title, name, formatdate(time.time() - days * 86400), secs, base, name) for name, title, secs, days in EPISODES)
    return ('<?xml version="1.0"?><rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel>'
            '<title>Mill Lane</title><itunes:author>Mill Lane</itunes:author><description>Made up.</description>%s'
            '</channel></rss>' % items).encode()


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        print(self.command, self.path, self.headers.get("Range") or "", flush=True)

    def do_GET(self):
        name = self.path.lstrip("/")
        if name == "mill.xml":
            return self.give(200, "application/rss+xml", feed("http://127.0.0.1:%d" % self.server.server_address[1]))
        if name not in [e[0] for e in EPISODES]:
            return self.give(404, "text/plain", b"")
        data = (FOLDER / name).read_bytes()
        m = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range") or "")
        if not m:
            return self.give(200, "audio/mp4", data)
        first, last = int(m[1]), min(int(m[2] or len(data)), len(data) - 1)
        self.give(206, "audio/mp4", data[first:last + 1], "bytes %d-%d/%d" % (first, last, len(data)))

    def give(self, status, kind, body, part=""):
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Accept-Ranges", "bytes")
        if part:
            self.send_header("Content-Range", part)
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):     # the player has what it wants
            self.close_connection = True


if __name__ == "__main__":
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    print("http://127.0.0.1:%d" % server.server_address[1], flush=True)
    server.serve_forever()
