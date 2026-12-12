"""Serve dist/ locally with mocked TV CGI endpoints for UI development.

The real TV serves the launcher from 127.0.0.1:8090 with /cgi-bin/status and
/cgi-bin/action. This preview never contacts the TV; actions are only logged.
Set PREVIEW_ROUTE=ppp0|eth1|none to try the different network states.
"""

from __future__ import annotations

import json
import os
import sys
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

DIST = Path(__file__).resolve().parent.parent / "dist"


class Handler(SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=str(DIST), **kwargs)

    def _json(self, payload: dict) -> None:
        body = json.dumps(payload).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:  # noqa: N802
        url = urlparse(self.path)
        if url.path == "/cgi-bin/status":
            route = os.environ.get("PREVIEW_ROUTE", "eth1")
            self._json({
                "uptimeSeconds": 93784, "memoryTotalKb": 1468000, "memoryFreeKb": 412000,
                "dataFreeKb": 2100000, "sshReady": True,
                "ip": "192.0.2.121" if route == "ppp0" else "192.0.2.120",
                "netwatchRunning": True, "cpuLoad": "0.62", "kernelVersion": "3.10.40",
                "defaultInterface": route, "usbEthernetRunning": True,
                "usbEthernetMode": "lan" if route == "ppp0" else "direct",
                "usbLink": True, "usbSpeedMbps": 1000, "appLaunchReady": True,
            })
            return
        if url.path == "/cgi-bin/firetv":
            query = parse_qs(url.query)
            if query.get("op", [""])[0] in ("park", "home"):
                self._json({"ok": True})
                return
            if query.get("op", [""])[0] == "launch":
                print("Fire TV launch (mock):", query.get("pkg"), file=sys.stderr)
                self._json({"ok": True, "pkg": query.get("pkg", [""])[0]})
                return
            pkgs = ["com.amazon.bueller.music", "com.amazon.shoptv.firetv.client", "com.amazon.firetv.youtube",
                    "com.bskyb.nowtv.beta", "com.channel4.ondemand", "tv.twitch.android.viewer", "uk.co.bbc.iplayer",
                    "com.amazon.firebat", "com.amazon.firetv.troubleshooting", "air.ITVMobilePlayer",
                    "com.disney.disneyplus", "com.netflix.ninja", "com.spotify.tv.android", "org.jellyfin.androidtv"]
            self._json({"ok": True, "apps": [{"pkg": p, "cmp": p + "/.Main"} for p in pkgs]})
            return
        if url.path == "/cgi-bin/action":
            query = parse_qs(url.query)
            print("TV action (mock):", query, file=sys.stderr)
            self._json({"ok": True, "action": query.get("name", [""])[0], "native": True})
            return
        super().do_GET()


def main() -> None:
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8090
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()


if __name__ == "__main__":
    main()
