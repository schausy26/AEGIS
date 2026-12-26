#!/usr/bin/env python3
"""Offline-only fixture protocol stub; never performs model inference."""
import json
import time
from http.server import BaseHTTPRequestHandler, HTTPServer

MAX_BODY = 3_000_000


class Handler(BaseHTTPRequestHandler):
    count = 0
    duplicate = False

    def log_message(self, *_args):
        pass

    def do_POST(self):
        try:
            self.connection.settimeout(5)
            length = int(self.headers.get("Content-Length", "0"))
            if Handler.count >= 1:
                Handler.duplicate = True
                raise ValueError("unexpected second request")
            if self.path != "/api/generate" or not 0 < length <= MAX_BODY:
                raise ValueError("unexpected request")
            request = json.loads(self.rfile.read(length))
            if request.get("model") != "qwen3.5:9b" or not request.get("images"):
                raise ValueError("unexpected request")
        except (ValueError, TypeError, TimeoutError):
            self.send_error(400)
            return
        action = "press_fixture_button"
        Handler.count += 1
        data = json.dumps({"model": "qwen3.5:9b", "done": True, "done_reason": "stop",
                           "response": json.dumps({"version": 1, "action": action})}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)
        print(f"fixture response {Handler.count}: {action}", flush=True)


if __name__ == "__main__":
    with HTTPServer(("127.0.0.1", 11434), Handler) as server:
        server.timeout = 1
        deadline = time.monotonic() + 90
        print("Deterministic fixture stub ready; no AI inference", flush=True)
        while Handler.count < 1 and time.monotonic() < deadline:
            server.handle_request()
        if Handler.count != 1:
            raise SystemExit("Fixture did not request a plan within 90 seconds")
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline and not Handler.duplicate:
            server.handle_request()
        if Handler.duplicate:
            raise SystemExit("Unexpected second model request after fixture action")
        print("One response sent with no second request; check native fixture verification", flush=True)
