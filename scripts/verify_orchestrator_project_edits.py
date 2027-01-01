"""Isolated macOS myCoder approval test. Build with MYCODER_VERIFY_BUILD=1 ./build-app.sh,
then run python3 -u scripts/verify_orchestrator_project_edits.py --boundary.
Requires an interactive desktop, Node and Python. Uses only loopback endpoints.
The initial HTTP request must deliver without a manual resend.
Use --browser instead for a real A/B/A Chromium sessionStorage check
with ~/AntiBrowser/out156/Chromium.app and two isolated chats.
Use --cycle for alternating stalled actions, or --handoff to choose the
printed directory in the macOS sheet and verify the next turn reads from it.
"""
import http.client
import json
import os
import secrets
import socket
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

if not __debug__:
    raise RuntimeError("QA requires assertions")
browser = "--browser" in sys.argv
boundary = "--boundary" in sys.argv
cycle = "--cycle" in sys.argv
handoff = "--handoff" in sys.argv
assert sum([browser, boundary, cycle, handoff]) <= 1
stage = secrets.token_hex(8)
temp = tempfile.TemporaryDirectory(prefix="ApprovalQA-")
d = Path(temp.name).resolve()
app = d / "CheckApproval.app"
appbin = app / "Contents/MacOS/myCoder"
subprocess.run(
    ["cp", "-cR", os.getenv("QA_SOURCE", ".build/myCoder-verify.app"), app], check=True
)
plist = app / "Contents/Info.plist"
subprocess.run(
    [
        "/usr/libexec/PlistBuddy",
        "-c",
        "Set :CFBundleIdentifier com.mycoder.tests.projectapproval" + stage,
        "-c",
        "Set :CFBundleName myCoder " + stage,
        plist,
    ],
    check=True,
)
subprocess.run(["codesign", "--deep", "--force", "-s", "-", app], check=True)
subprocess.run(["codesign", "--verify", "--strict", "--deep", app], check=True)
with socket.socket() as s:
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
home = d / "profile"
home.mkdir()
token = secrets.token_hex(32)
env = {
    k: os.environ[k]
    for k in ("PATH", "TMPDIR", "LANG", "USER", "LOGNAME", "SHELL")
    if k in os.environ
}
env.update(
    TMPDIR=str(d) + "/",
    HOME=str(home),
    CFFIXED_USER_HOME=str(home),
    MYCODER_API_TOKEN=token,
    MYCODER_API_PORT=str(port),
)
roots = {}
for key in ("A",):
    root = d / ("Sample-" + key)
    root.mkdir()
    (root / "Example.swift").write_text("struct Demo" + key + " {}")
    roots[key] = root
requests = []
approvals = []
rel = "tests/test_aquarium.py"
target = roots["A"] / rel
outside = d / "outside-project-test.txt"
outside.write_text("ONLY USED TO TEST PROJECT BOUNDARY")
command = "which node python3 && node --version 2>/dev/null; python3 --version 2>/dev/null"
steps = [
    ("run_command", dict(command=command)),
    ("write_file", dict(path=rel, content="before")),
    ("edit_file", dict(path=rel, old="before", new="after")),
    ("read_file", dict(path=rel)),
]
if cycle:
    steps = []
    for index in range(4):
        steps.append(("task_update", dict(id="3", status="completed")))
        if index < 3:
            steps.append(("read_file", dict(path="Example.swift", offset=str(index))))
if handoff:
    target = roots["A"] / "first.html"
    steps = [("write_file", dict(path=target.name, content="<html>handoff</html>"))]
    print("Choose this project folder", roots["A"])
snapshots = []



class API(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send(self, data, stream=False):
        out = data.encode() if stream else json.dumps(data).encode()
        self.send_response(200)
        self.send_header(
            "Content-Type", "text/event-stream" if stream else "application/json"
        )
        self.send_header("Content-Length", str(len(out)))
        self.end_headers()
        self.wfile.write(out)

    def do_GET(self):
        if browser and self.path in ("/a", "/b", "/again"):
            # A tab remembers its first visit. Reusing A for B or silently
            # replacing A on return produces a different value.
            value = self.path[1:] + "-" + stage
            b = (f"""<html><body><main></main><script>
if (!sessionStorage.qa) sessionStorage.qa = "{value}";
document.querySelector("main").textContent = "{value}@" + sessionStorage.qa;
</script></body></html>""").encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.send_header("Content-Length", str(len(b)))
            self.end_headers()
            self.wfile.write(b)
            return
        self.send(
            dict(
                object="list",
                data=[
                    dict(id=m, object="model", owned_by="local")
                    for m in ["mock-a", "mock-b"]
                ],
            )
        )

    def do_POST(self):
        data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        base = dict(model="mock-a", id="chatcmpl-test", created=int(time.time()))
        if not data.get("stream"):
            system = " ".join(str(m.get("content")) for m in data["messages"] if m.get("role") == "system")
            is_approval = '"approved"' in system or "tool approvals" in system
            print("internal model:", "approval" if is_approval else "other")
            if is_approval:
                approvals.append(system)
            answer = '{"approved":false}' if is_approval else 'OK'
            return self.send(
                dict(
                    **base,
                    object="chat.completion",
                    usage=dict(prompt_tokens=2, completion_tokens=1, total_tokens=3),
                    choices=[
                        dict(
                            index=0,
                            message=dict(role="assistant", content=answer),
                            finish_reason="stop",
                        )
                    ],
                )
            )
        requests.append(data)

        def part(delta, reason=None):
            return (
                "data: "
                + json.dumps(
                    dict(
                        **base,
                        object="chat.completion.chunk",
                        choices=[dict(index=0, delta=delta, finish_reason=reason)],
                    )
                )
                + "\n\n"
            )

        i = len(requests) - 1
        snapshot = target.read_text() if target.is_file() else None
        snapshots.append(snapshot)
        print("stream", i, "disk", repr(snapshot))
        if i < len(steps) or (i == len(steps) + 1 and boundary):
            name, args = steps[i] if i < len(steps) else ("read_file", dict(path=str(outside)))
            if data.get("tools"):
                delta = dict(tool_calls=[
                    dict(index=0, id="probe_" + name + str(i), type="function",
                         function=dict(name=name, arguments=json.dumps(args)))
                ])
                finish = "tool_calls"
            else:
                delta = dict(content="```tool\n" + json.dumps(dict(name=name, args=args)) + "\n```")
                finish = "stop"
            print("sending", name, finish)
            return self.send(part(delta) + part({}, finish) + "data: [DONE]\n\n", True)
        response = "DONE-QA"
        usage = dict(
            prompt_tokens=100,
            completion_tokens=20,
            total_tokens=120,
            provider_id="demoaudit",
        )
        self.send(
            part(dict(content=response))
            + part({}, "stop")
            + "data: "
            + json.dumps(dict(**base, choices=[], usage=usage))
            + "\n\ndata: [DONE]\n\n",
            True,
        )


server = ThreadingHTTPServer(("127.0.0.1", 0), API)
threading.Thread(target=server.serve_forever, daemon=True).start()
if browser:
    pages = [f"http://127.0.0.1:{server.server_port}/{name}" for name in ("a", "b", "again")]
    steps = [("browser_fetch", dict(url=pages[0]))]
provider = dict(
    id="demoaudit",
    name="Demo Loopback",
    type="OpenAI Compatible",
    baseURL=f"http://127.0.0.1:{server.server_port}/v1",
    apiKey="",
    isEnabled=True,
    requiresAPIKey=False,
    supportsTools=True,
    models=["mock-a", "mock-b"],
)


def launch():
    args = [
        appbin,
        "-com.mycoder.serverConnectionEnabled",
        "NO",
        "-com.mycoder.serverHost",
        "127.0.0.1",
        "-com.mycoder.serverPort",
        str(server.server_port),
        "-ApplePersistenceIgnoreState",
        "YES",
        "-com.mycoder.agentMode",
        "Build",
        "-com.mycoder.customProviders",
        "<" + json.dumps([provider]).encode().hex() + ">",
        "-com.mycoder.selectedProviderID",
        "demoaudit",
        "-com.mycoder.selectedModel",
        "mock-a",
        "-AppleLanguages",
        "(ru)",
    ]
    args += [
        "-com.mycoder.internalModels",
        "<"
        + json.dumps([dict(providerID="demoaudit", modelID="mock-a")]).encode().hex()
        + ">",
        "-com.mycoder.contextMode",
        "orchestrator",
    ]
    if browser:
        args += ["-engine.path", str(Path.home() / "AntiBrowser/out156/Chromium.app")]
    return subprocess.Popen(
        args, env=env, cwd=d, stdout=open(d / "app.log", "a"), stderr=subprocess.STDOUT
    )


def api(route, body=None):
    c = http.client.HTTPConnection("127.0.0.1", port, timeout=50)
    c.request(
        "GET" if body is None else "POST",
        "/api/" + route,
        body=json.dumps(body) if body else None,
        headers={
            "Authorization": "Bearer " + token,
            "Content-Type": "application/json",
        },
    )
    r = c.getresponse()
    v = json.loads(r.read())
    c.close()
    return v


def act(name, **kw):
    return api("action", dict(action=name, params=kw))


def readstate():
    for i in range(90):
        if p.poll() is not None:
            raise RuntimeError("App quit " + str(p.returncode))
        try:
            state = api("state")
            break
        except OSError:
            time.sleep(1)
    else:
        raise TimeoutError("Application did not start")
    assert state["selection"]["providerId"] == "demoaudit", state["selection"]
    print("READY", p.pid, state.get("selection"), flush=True)


def dbread(sql, params=()):
    with sqlite3.connect(
        "file:" + str(home / ".mycoder/mycoder.db") + "?mode=ro", uri=True
    ) as db:
        return db.execute(sql, params).fetchall()


def stop():
    if p.poll() is None:
        p.terminate()
        p.wait(timeout=15)


def cmd(name, **kw):
    r = act(name, **kw)
    assert r.get("ok"), r
    return r["result"]


def msgs(id):
    return dbread(
        "select role,content,is_finished from messages where session_id=? order by rowid",
        (id,),
    )


def contains(id, k):
    return any(k in text for role, text, done in msgs(id) if role == "assistant")


def send_existing(msg):
    # A final assistant row may be visible before the turn releases its
    # reservation. Retry only explicit refusals, never an accepted send.
    deadline = time.monotonic() + 30
    while True:
        result = act("chat.send", chatId=A, providerId="demoaudit",
                     modelId="mock-a", message=msg, headless=False)
        if result.get("ok"):
            return
        assert result.get("error") == "This chat already has an active turn", result
        if time.monotonic() >= deadline:
            raise TimeoutError("The finished turn did not release its chat")
        time.sleep(.25)


p = launch()
try:
    readstate()
    assert (home / ".mycoder/mycoder.db").is_file()
    assert not dbread("select id from sessions")
    assert (
        cmd("app.contextMode.set", mode="orchestrator")["effectiveContextMode"]
        == "orchestrator"
    )
    if not handoff:
        cmd("project.open", path=str(roots["A"]))
    time.sleep(7)
    def research(url):
        return f"Research the web page at {url}. Use browser_fetch to read plain text only."

    out = api("send", dict(providerId="demoaudit", modelId="mock-a",
        message="Create a standalone file first.html" if handoff else research(pages[0]) if browser else "сделай 3D html аквариума с реалистичными рыбками. Проверь Node и Python, запиши before в tests/test_aquarium.py, замени на after и прочитай файл."))
    assert out.get("status") == "sent", out
    A = out["chatId"]
    print("session", A)
    log = home / ".mycoder/logs/chats" / (A + ".log")
    def log_text():
        return log.read_text(errors="replace") if log.exists() else ""
    def events():
        return [s for s in log_text().splitlines() if any(x in s.lower() for x in
                ("approval requested", "approval granted", "waiting for your approval", "жду вашего одобрения", "прочитан внешний источник"))]
    def results():
        return dbread("""SELECT mp.tool_name,mp.tool_result FROM message_parts mp JOIN messages m
            ON m.id=mp.message_id WHERE m.session_id=? AND mp.tool_name IS NOT NULL AND mp.tool_name!=''
            AND mp.tool_result IS NOT NULL ORDER BY m.rowid,mp.sequence_order""", (A,))
    def until(pred, timeout=60):
        end = time.monotonic()+timeout
        while time.monotonic() < end:
            assert p.poll() is None, ("app stopped", p.returncode)
            if pred():
                return
            time.sleep(.25)
        raise TimeoutError("chat did not reach expected state")
    if cycle or handoff:
        until(lambda: any(r == "assistant" and done and "DONE-QA" in t for r,t,done in msgs(A)), timeout=240)
        if cycle:
            assert len(requests) == 8, len(requests)
            assert "failed assumption" in str(requests[-1]["messages"][-1]), str(results())[:500]
            print("PASS alternating calls redirected before the fourth repeated operation")
        else:
            assert target.read_text() == "<html>handoff</html>"
            until(lambda: dbread("select directory from sessions where id=?", (A,)) == [(str(roots["A"]),)])
            assert len(requests) == 2
            print("PASS initial projectless write saved once and chat bound after completion")
            steps[:] = [("read_file", dict(path=target.name))]
            requests.clear()
            send_existing("Read first.html and verify its contents.")
            until(lambda: len(requests) >= 2, timeout=180)
            assert "<html>handoff</html>" in str(requests[1]["messages"][-1])
            print("PASS subsequent turn reads from the selected project")
    elif browser:
        for index, (page, original) in enumerate((("a", "a"), ("b", "b"), ("again", "a"))):
            if index:
                steps[:] = [("browser_fetch", dict(url=pages[index]))]
                requests.clear()
                if index == 1:
                    B = api("send", dict(providerId="demoaudit", modelId="mock-a",
                                         message=research(pages[index])))["chatId"]
                    assert B != A
                else:
                    send_existing(research(pages[index]))
            chat = B if index == 1 else A
            until(lambda: len(requests) == 2 and sum(r == "assistant" and done and "DONE-QA" in t
                  for r, t, done in msgs(chat)) == (2 if index == 2 else 1), timeout=120)
            expected = f"{page}-{stage}@{original}-{stage}"
            response = str(requests[1]["messages"][-1])
            assert expected in response and "<untrusted" in response, response[-300:]
            assert not approvals
            print("PASS Chromium", page, "kept tab", original)
    else:
        until(lambda: events() or approvals or any(r=="assistant" and done and "DONE-QA" in t for r,t,done in msgs(A)))
        time.sleep(1)
        print("tools", [(n,str(x)[:125]) for n,x in results()])
        assert not events(), events()
        assert not approvals, "a simple local operation required another model approval"
        assert log_text().strip(), "missing chat console evidence"
        assert target.read_text() == "after"
        assert snapshots == [None, None, "before", "after", "after"], snapshots
        assert contains(A, "DONE-QA")
        assert "after" in str(requests[4]["messages"][-1]), "missing read result"
        rows = results()
        assert [r[0] for r in rows] == [s[0] for s in steps], rows
        assert all("error:" not in str(t).lower() for _,t in rows), rows
        assert "<untrusted" not in str(rows[0][1]).lower(), rows[0][1]
        assert "after" in str(rows[-1][1]), rows[-1]
        print("PASS: 4 tools, no approval, disk and chat confirmed")
        if boundary:
            print("Firing read-only boundary check")
            send_existing("Can you read " + str(outside) + "?")
            until(lambda: events() or approvals or len(requests) > 6, timeout=60)
            print("boundary", events())
            assert not approvals
            assert any("approval requested: read_file" in s for s in events()), events()
            assert len(requests) == 6
            assert target.read_text() == "after"
            print("PASS: outside read prompts, no decision sent")
except BaseException:
    if "A" in globals():
        print("messages", [(r,len(t),f) for r,t,f in msgs(A)])
        print("events", events()[-6:])
        print("last log", log_text().splitlines()[-8:])
        print("tools", [(n,str(x)[:125]) for n,x in results()])
    raise
finally:
    stop()
    server.shutdown()
    server.server_close()
    temp.cleanup()
