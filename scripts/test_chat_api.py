"""Exercise the CLI against a local HTTP fixture on an ephemeral port."""

from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
from pathlib import Path
import subprocess
import sys
import threading
import unittest


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.server.requests.append((self.path, self.headers, payload))
        self.send_response(self.server.status)
        if self.server.status == 307:
            self.send_header("Location", "/redirect")
        self.end_headers()
        self.wfile.write(self.server.body)

    def log_message(self, *args):
        pass


class ChatAPITests(unittest.TestCase):
    def setUp(self):
        server = self.server = HTTPServer(("127.0.0.1", 0), Handler)
        server.requests = []
        server.status = 200
        server.body = b'{"status":"answered","chatId":"c"}'
        thread = threading.Thread(target=server.serve_forever, args=(0.02,), daemon=True)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(thread.join)
        self.addCleanup(server.shutdown)

    def cli(self, *args, stdin="", token="local-test-token"):
        env = dict(os.environ, MYCODER_API_PORT=str(self.server.server_port),
                   MYCODER_API_TOKEN=token, http_proxy="http://127.0.0.1:0", no_proxy="")
        proc = subprocess.run([sys.executable, Path(__file__).with_name("chat-api.py"), *args],
                              input=stdin, text=True, capture_output=True, env=env, timeout=5)
        self.assertNotIn("local-test-token", proc.stdout + proc.stderr)
        return proc

    def test_stdin_headless(self):
        message = "Привет 🐈\nВторая строка"
        proc = self.cli("--headless", "--provider-id", "p", "--model-id", "m",
                        "--chat-id", "c", "--timeout", "5", stdin=message)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(json.loads(proc.stdout), json.loads(self.server.body))
        (path, headers, payload), = self.server.requests
        self.assertEqual(path, "/api/send-and-wait")
        self.assertEqual(headers["Host"], f"127.0.0.1:{self.server.server_port}")
        self.assertEqual(headers["X-MyCoder-Token"], "local-test-token")
        self.assertEqual(headers["Content-Type"], "application/json")
        self.assertEqual(payload, {"message": message, "timeoutSec": 5, "headless": True,
                                   "chatId": "c", "providerId": "p", "modelId": "m"})

    def test_defaults(self):
        proc = self.cli("hello")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.server.requests[0][2], {"message": "hello", "timeoutSec": 180})

    def test_invalid_input_makes_no_request(self):
        for args, token in [(("hello",), ""), (("hello",), "local-test-token\r\nx"),
                            ((), "t"), (("--port", "65536", "hello"), "t"),
                            (("--timeout", "0", "hello"), "t")]:
            self.assertEqual(self.cli(*args, token=token).returncode, 2)
        self.assertEqual(self.server.requests, [])

    def test_failure_does_not_report_success(self):
        for body in (b'{"status":"timeout"}', b'{"error":"not ready"}', b'[]', b"invalid"):
            self.server.body = body
            self.assertEqual(self.cli("hello").returncode, 1)

    def test_no_redirect_or_retry(self):
        self.server.status = 307
        result = self.cli("hello")
        self.assertEqual(result.returncode, 1)
        self.assertIn("307", result.stderr)
        self.assertEqual(len(self.server.requests), 1)


if __name__ == "__main__":
    unittest.main()
