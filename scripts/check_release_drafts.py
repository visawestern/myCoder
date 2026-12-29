"""Reproduce R10 on a disposable, separately signed copy of the macOS release."""
import http.client
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess
import tempfile
import time


def exercise(root):
    home = root / "home"
    home.mkdir()
    copy = root / "DraftCheck.app"
    subprocess.run(["ditto", "myCoder.app", copy], check=True)
    identifier = "com.mycoder.tests.drafts." + secrets.token_hex(8)
    subprocess.run(["/usr/libexec/PlistBuddy", "-c", "Set :CFBundleIdentifier " + identifier,
                    copy / "Contents/Info.plist"], check=True)
    subprocess.run(["codesign", "--force", "--deep", "-s", "-", copy], check=True)
    token = secrets.token_hex(32)
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        port = listener.getsockname()[1]
    env = {key: os.environ[key] for key in ("PATH", "USER", "LOGNAME", "SHELL", "LANG") if key in os.environ}
    env.update(HOME=str(home), CFFIXED_USER_HOME=str(home), MYCODER_API_TOKEN=token,
               MYCODER_API_PORT=str(port), TMPDIR=str(root) + "/")

    def action(name, **params):
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=30)
        try:
            conn.request("POST", "/api/action", json.dumps(dict(action=name, params=params)),
                         {"Authorization": "Bearer " + token, "Content-Type": "application/json"})
            return json.loads(conn.getresponse().read())
        finally:
            conn.close()

    ids = []
    for restart in (False, True):
        with subprocess.Popen([copy / "Contents/MacOS/myCoder", "-ApplePersistenceIgnoreState", "YES"],
                              cwd=root, env=env) as app:
            try:
                for _ in range(90):
                    if app.poll() is not None:
                        raise RuntimeError("Application exited during startup")
                    try:
                        ready = action("session.list")
                        if not ready.get("ok"):
                            raise RuntimeError("Could not authenticate test instance")
                        break
                    except ConnectionRefusedError:
                        time.sleep(1)
                else:
                    raise TimeoutError("API unavailable")
                if not (home / ".mycoder/mycoder.db").is_file():
                    raise RuntimeError("Missing isolated database")
                if not restart:
                    for title in ("first", "second", "idle"):
                        ids.append(action("session.new", title=title)["result"]["id"])
                    for i in range(100):
                        value = "Draft " + str(i)
                        result = action("session.draft", id=ids[i % 2], text=value)
                        if result["result"]["text"] != value:
                            raise RuntimeError("Write mismatch")
                    if action("session.draft", id="missing", text="invalid").get("ok"):
                        raise RuntimeError("Missing chat accepted a draft")
                for i in (98, 99):
                    if action("session.draft", id=ids[i % 2])["result"]["text"] != "Draft " + str(i):
                        raise RuntimeError("Draft mismatch")
            finally:
                if app.poll() is None:
                    app.terminate()
                    try:
                        app.wait(timeout=15)
                    except subprocess.TimeoutExpired:
                        app.kill()
                        raise
    print("PASS: 100 saves, missing chat rejected, both drafts restored after restart")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="draft-release-") as folder:
        exercise(Path(folder).resolve())
