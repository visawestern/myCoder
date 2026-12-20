#!/usr/bin/env python3
"""Send one turn to the local myCoder API and print its JSON response."""

import argparse
from http.client import HTTPConnection, HTTPException
import json
import os
import sys


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("message", nargs="?", help="Prompt (default: stdin)")
    parser.add_argument("--chat-id", help="Continue an existing chat")
    parser.add_argument("--provider-id")
    parser.add_argument("--model-id")
    parser.add_argument("--headless", action="store_true", help="Run without a chat panel")
    parser.add_argument("--port", type=int, default=os.getenv("MYCODER_API_PORT", "8766"))
    parser.add_argument("--timeout", type=int, default=180, help="API wait time in seconds")
    args = parser.parse_args()
    token = os.getenv("MYCODER_API_TOKEN", "").strip()
    if not token or not token.isascii() or not token.isprintable():
        parser.error("Set MYCODER_API_TOKEN to the local API token")
    if not 1 <= args.port <= 65535 or args.timeout < 1:
        parser.error("Expected port 1–65535 and a positive timeout")
    message = sys.stdin.read() if args.message is None else args.message
    if not message.strip():
        parser.error("A nonempty message is required")

    body = {"message": message, "timeoutSec": args.timeout}
    for key, value in (("chatId", args.chat_id), ("providerId", args.provider_id),
                       ("modelId", args.model_id)):
        if value is not None:
            body[key] = value
    if args.headless:
        body["headless"] = True

    # The local token must stay on loopback. HTTPConnection ignores proxy
    # settings and does not follow redirects.
    conn = HTTPConnection("127.0.0.1", args.port, timeout=args.timeout + 10)
    try:
        conn.request("POST", "/api/send-and-wait", json.dumps(body).encode(),
                     {"X-MyCoder-Token": token, "Content-Type": "application/json"})
        response = conn.getresponse()
        if response.status != 200:
            print(f"myCoder API returned HTTP {response.status}", file=sys.stderr)
            return 1
        result = json.load(response)
        if not isinstance(result, dict):
            raise ValueError
    except (OSError, HTTPException, ValueError, OverflowError) as exc:
        print(f"myCoder API request failed ({type(exc).__name__})", file=sys.stderr)
        return 1
    finally:
        conn.close()

    print(json.dumps(result, ensure_ascii=False))
    return 0 if result.get("status") == "answered" else 1


if __name__ == "__main__":
    sys.exit(main())
