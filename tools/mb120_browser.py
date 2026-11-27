"""Inspect or navigate the MB120 Opera browser through its debug endpoint."""

from __future__ import annotations

import argparse
import base64
import json
import time
import urllib.request
from pathlib import Path

import websocket
from mb120_discovery import find_tv_host


def browser_pages(host: str, port: int) -> list[dict]:
    with urllib.request.urlopen(f"http://{host}:{port}/json", timeout=6) as response:
        return json.load(response)


def request(ws: websocket.WebSocket, request_id: int, method: str, **params: object) -> dict:
    payload: dict[str, object] = {"id": request_id, "method": method}
    if params:
        payload["params"] = params
    ws.send(json.dumps(payload))
    while True:
        message = json.loads(ws.recv())
        if message.get("id") == request_id:
            return message


def default_tv_host() -> str:
    return find_tv_host((4725, 1986))



def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("url", nargs="?", help="URL to open in the active TV browser page")
    parser.add_argument("--host", help="TV address; otherwise discover it by its MAC")
    parser.add_argument("--port", type=int, default=4725)
    parser.add_argument("--screenshot", type=Path, help="Save a PNG captured by the TV browser")
    parser.add_argument("--expression", help="Evaluate a read-only JavaScript expression")
    parser.add_argument(
        "--refresh",
        action="store_true",
        help="Clear the browser's HTTP cache (not cookies/storage) and hard-reload the page",
    )
    args = parser.parse_args()
    if not args.host:
        try:
            args.host = default_tv_host()
        except (RuntimeError, OSError) as error:
            parser.exit(1, str(error) + "\n")

    all_pages = [page for page in browser_pages(args.host, args.port) if page.get("type") == "page"]
    pages = [page for page in all_pages if not str(page.get("url", "")).startswith("opera://")]
    if not pages and all_pages and args.url:
        pages = all_pages
    elif not pages:
        raise RuntimeError("No debuggable TV browser page is open")


    ws = websocket.create_connection(
        pages[0]["webSocketDebuggerUrl"], timeout=20, suppress_origin=True
    )

    try:
        request(ws, 1, "Page.enable")
        if args.refresh:
            # Opera caches the home page heuristically; after a deploy the old
            # copy can otherwise keep being shown for days.
            request(ws, 5, "Network.enable")
            request(ws, 6, "Network.clearBrowserCache")
            if not args.url:
                request(ws, 7, "Page.reload", ignoreCache=True)
                time.sleep(3)
        if args.url:
            result = request(ws, 2, "Page.navigate", url=args.url)
            if "error" in result:
                raise RuntimeError(result["error"])
            time.sleep(2)
        expression = args.expression or "JSON.stringify({url:location.href,title:document.title,ready:document.readyState})"
        result = request(
            ws,
            3,
            "Runtime.evaluate",
            expression=expression,
            returnByValue=True,
        )
        value = result["result"]["result"].get("value")
        if args.expression:
            print(json.dumps(value, indent=2))
        else:
            print(json.dumps(json.loads(value or "{}"), indent=2))
        if args.screenshot:
            screenshot = request(ws, 4, "Page.captureScreenshot", format="png")
            args.screenshot.parent.mkdir(parents=True, exist_ok=True)
            args.screenshot.write_bytes(base64.b64decode(screenshot["result"]["data"]))
            print(f"Screenshot saved to {args.screenshot}")
        return 0
    finally:
        ws.close()


if __name__ == "__main__":
    raise SystemExit(main())
