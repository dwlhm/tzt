#!/usr/bin/env python3
"""Drives the real binary through a real terminal device and checks what it
writes, what it leaves behind, and how long a key takes.

usage: e2e.py <tzt binary> [--slow | --any-speed]

--any-speed is for machines that others use too: what takes longer than its
budget is told and does not fail. A key without an answer still does.
"""
import base64, fcntl, os, pathlib, pty, re, select, signal, statistics, struct, subprocess, sys, tempfile, termios, time, unicodedata, zlib

BINARY = str(pathlib.Path(sys.argv[1]).resolve())
# The budgets of the performance law.
KEY_P99_MS, STARTUP_MS = 2.0, 10.0
if "--slow" in sys.argv:  # shows that the performance law can fail
    KEY_P99_MS, STARTUP_MS = 0.01, 0.01
FRAME_END = b"\x1b[?2026l"
failures = []


def check(ok, what):
    print("ok   " if ok else "FAIL ", what)
    if not ok:
        failures.append(what)


def check_time(took, budget, what):
    if "--any-speed" in sys.argv and budget <= took < float("inf"):
        print("slow ", what)
    else:
        check(took < budget, what)


class Terminal:
    """A screen of cells that understands what tzt sends."""

    def __init__(self, args, rows=24, columns=80, env=None, cwd=None, signals=False):
        """signals: Ctrl-c is one for what runs in it, as in a real terminal."""
        self.rows, self.columns = rows, columns
        self.raw = bytearray()
        self.master, slave = pty.openpty()
        self.resize(rows, columns)
        self.before = termios.tcgetattr(slave)
        self.started = time.perf_counter()
        self.process = subprocess.Popen([BINARY, *args], stdin=slave, stdout=slave, stderr=slave,
                                        start_new_session=True, env={**os.environ, **(env or {})}, cwd=cwd,
                                        preexec_fn=(lambda: fcntl.ioctl(0, termios.TIOCSCTTY, 0)) if signals else None)
        self.spawned = time.perf_counter()
        self.slave = slave
        # macOS inspects a new binary on its first start, so wait for output.
        self.first = self.frame()

    def resize(self, rows, columns):
        self.rows, self.columns = rows, columns
        fcntl.ioctl(self.master, termios.TIOCSWINSZ, struct.pack("HHHH", rows, columns, 0, 0))

    def read(self, timeout):
        if not select.select([self.master], [], [], timeout)[0]:
            return False
        data = os.read(self.master, 1 << 16)
        self.raw += data
        return data != b""

    def frame(self, timeout=5.0):
        """Reads up to the end of the next frame."""
        seen = len(self.raw)
        while self.raw.find(FRAME_END, seen) < 0:
            seen = max(seen, len(self.raw) - len(FRAME_END))
            if not self.read(timeout):
                return False
        return True

    def settle(self, quiet=0.15):
        while self.read(quiet):
            pass

    def send(self, data):
        os.write(self.master, data if isinstance(data, bytes) else data.encode())

    def screen(self):
        cells, row, column, top, bottom = {}, 0, 0, 0, self.rows - 1
        for m in re.finditer(rb"\x1b\[([?>=<]?)([0-9;:]*)([ ]?[@-~])|\x1b\][^\x1b\x07]*(?:\x1b\\|\x07)|\x1b_[^\x1b]*\x1b\\|([^\x1b]+)", self.raw):
            private, numbers, final, text = m.groups()
            if text is not None:
                for ch in text.decode("utf-8", "replace"):
                    if unicodedata.combining(ch) or unicodedata.category(ch) == "Mn": continue
                    if ch == "\r": column = 0
                    elif ch == "\n": row += 1
                    else: cells[row, column] = ch; column += 1
            elif final == b"H":
                parts = [int(n or 1) for n in (numbers or b"1;1").split(b";")]
                row, column = parts[0] - 1, (parts + [1])[1] - 1
            elif final == b"J" and not private:
                cells = {}
            elif final == b"K":
                for c in range(column, self.columns): cells.pop((row, c), None)
            elif final == b"r" and not private:
                top, bottom = (int(n) - 1 for n in numbers.split(b";")) if numbers else (0, self.rows - 1)
            elif final in (b"S", b"T"):
                by = int(numbers or 1) * (1 if final == b"S" else -1)
                cells = {(r - by if top <= r <= bottom else r, c): ch for (r, c), ch in cells.items()
                         if not top <= r <= bottom or top <= r - by <= bottom}
        return ["".join(cells.get((r, c), " ") for c in range(self.columns)).rstrip() for r in range(self.rows)]

    def end(self, timeout=5):
        deadline = time.time() + timeout
        while self.process.poll() is None and time.time() < deadline:
            self.read(0.05)
        if self.process.poll() is None:
            self.process.kill()
            return None
        self.settle(0.05)
        return self.process.returncode


def given_back(t):
    return (termios.tcgetattr(t.master)[:4] == t.before[:4] and t.raw.rstrip().endswith(b"\x1b[?1049l")
            and b"\x1b[<u" in t.raw and b"\x1b[?2004l" in t.raw)


# An agent that has much to choose from and to tell, and answers until it is ended.
AGENT = r'''
import json, os, sys, threading, time
if sys.argv[1:2] == ["login"]:
    who = input('Who are you? ')
    if who == "crash":
        import tty; tty.setraw(0); os.kill(os.getpid(), 9)
    open("login", "w").write(f"{who} {os.environ['AS']} {sys.stdout.isatty()}")
    sys.exit(int(sys.argv[2]))
def send(message): sys.stdout.write(json.dumps({"jsonrpc": "2.0", **message}) + "\n"); sys.stdout.flush()
def tell(session, what, **more): send({"method": "session/update", "params": {"sessionId": session, "update": {"sessionUpdate": what, **more}}})
def say(session, text, who="agent"): tell(session, who + "_message_chunk", content={"type": "text", "text": text})
def choice(id, names): return {"id": id, "name": id.title(), "category": id, "type": "select", "currentValue": names[0], "options": [{"value": n, "name": n} for n in names]}
SETTINGS = {"configOptions": [choice("model", ["Large"] + [f"Model {i}" for i in range(199)]), choice("mode", ["Ask", "Plan"])]}
PART = "Some **words** with `code` and a [link](x.md).\n\n- one\n- two\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```python\nx = 1\n```\n\n"
def answer(session):
    while True: say(session, "more **words** come\n"); time.sleep(0.004)
count = 0
for line in sys.stdin:
    m = json.loads(line); id, params = m.get("id"), m.get("params") or {}
    result, session = {}, params.get("sessionId")
    match m.get("method"):
        case "initialize": result = {"protocolVersion": 1, "agentCapabilities": {"loadSession": True, "sessionCapabilities": {"list": {}}}, "authMethods": [{"id": how, "name": how, "type": "terminal", "args": ["login", code], "env": {"AS": "tester"}} for how, code in (("good", "0"), ("bad", "3"))]}
        case "session/new": count += 1; session = f"new{count}"; result = {"sessionId": session, **SETTINGS}
        case "session/list": result = {"sessions": [{"sessionId": f"s{i}", "cwd": params["cwd"], "title": f"Talk {i}", "updatedAt": f"2020-01-01T00:{(199 - i) // 60:02}:{(199 - i) % 60:02}Z"} for i in range(200)]}
        case "session/load":
            for i in range(20): say(session, f"question {i}", "user"); say(session, PART * 20)
            result = SETTINGS
        case "session/prompt": threading.Thread(target=answer, args=(session,), daemon=True).start(); continue
        case _:
            if id is None: continue
    send({"id": id, "result": result})
    if m["method"] in ("session/new", "session/load"): tell(session, "available_commands_update", availableCommands=[{"name": f"command{i}", "description": f"does {i}"} for i in range(200)])
'''

with tempfile.TemporaryDirectory() as name:
    dir = pathlib.Path(name).resolve()
    env = {
        "XDG_STATE_HOME": str(dir / "state"),
        "XDG_CONFIG_HOME": str(dir / "config"),
        "TZT_CONFIG": "",
    }
    work = dir / "work"
    work.mkdir()
    source = work / "code.odin"
    lines = [f"\tline_{i} := call(value, {i}) // comment" for i in range(20000)]
    source.write_text("\n".join(lines) + "\n")

    t = Terminal([str(source)], env=env)
    t.settle()
    check("line_0 := call(value, 0)" in t.screen()[0], "a file named on the command line is shown")
    t.send("iab\x1b"); t.settle()
    check("NORMAL" in "\n".join(t.screen()), "a lone Escape leaves insert mode")
    t.send(":w\r"); t.settle(0.5)
    check(source.read_text().startswith("ab\tline_0"), ":w writes the file")
    t.resize(10, 40); t.settle()
    shown = t.screen()
    check(any(shown[8:10]) and not any("\x1b" in r for r in shown), "a resize redraws")
    os.kill(t.process.pid, signal.SIGWINCH); t.settle()
    check(t.process.poll() is None, "a signal in the wait does not end it")
    t.send("Gdd"); t.send(":q\r"); t.settle()
    check(t.process.poll() is None, ":q keeps unsaved changes")
    t.send(":wq\r")
    check(t.end() == 0 and given_back(t), ":wq saves, exits 0 and gives the terminal back")
    check(len(source.read_text().splitlines()) == 19999, "the last change is on disk")

    # The clipboard belongs to the terminal: it gets text, and is asked for it.
    note = dir / "note.txt"
    note.write_text("one two\nthree\n")
    t = Terminal([str(note)], env=env)
    t.settle()
    copies = lambda text: b"\x1b]52;c;" + base64.b64encode(text) + b"\x1b\\"
    t.send("yy"); t.settle()
    check(copies(b"one two\n") in t.raw, "y copies to the clipboard of the system")
    column = t.screen()[0].index("two") + 1
    t.send(f"\x1b[<0;{column};1M\x1b[<32;{column + 2};1M\x1b[<0;{column + 2};1m"); t.settle()
    check(copies(b"two") in t.raw and b"\x1b[?1002h" in t.raw, "dragging the mouse copies, too")
    t.send('\x1b[27u"+px'); t.settle()
    check(b"\x1b]52;c;?\x1b\\" in t.raw and "one two" in t.screen()[0], '"+p asks the terminal, and keys wait')
    answer = copies(b"dd from elsewhere!")
    t.send(answer[:20]); t.settle(0.4); t.send(answer[20:]); t.settle()
    check("one twodd from elsewhere" in t.screen()[0] and "!" not in t.screen()[0], "what it has is pasted, then the keys go on")
    t.send(answer); t.settle()
    check("three" in t.screen()[1], "an answer that comes too late is no command")
    t.send("\x1b]52;c;=\x07"); t.settle(); t.send('"+p'); t.settle(); t.send("\x1b]52;c;=\x07"); t.settle()
    check(t.process.poll() is None and "three" in t.screen()[1], "nor does one that makes no sense do harm")
    seen = len(t.raw)
    t.send('yy"+p'); t.settle()
    check(0 <= t.raw.find(b"\x1b]52;c;b", seen) < t.raw.find(b"\x1b]52;c;?", seen), "what was copied is given before asking for it")
    t.send("\x1b[27u"); t.settle()
    t.send(":q!\r")
    check(t.end() == 0 and given_back(t) and b"\x1b[?1002l" in t.raw, "and the mouse is given back")

    t = Terminal([str(work)], env=env)
    t.settle()
    check("code.odin" in t.screen()[0], "a directory is shown as text")
    t.send("A.old\x1b"); t.send(":w\r"); t.settle(0.3)
    check(any(r.startswith("rename") for r in t.screen()), "saving it shows the plan first")
    t.send("y"); t.settle(0.3)
    check((work / "code.odin.old").exists() and not source.exists(), "yes renames")
    os.kill(t.process.pid, signal.SIGTERM)
    check(t.end() == 1 and given_back(t), "SIGTERM gives the terminal back")
    (work / "code.odin.old").rename(source)

    t = Terminal([str(source)], env=env)
    t.settle()
    os.kill(t.process.pid, signal.SIGSEGV)
    check(t.end() not in (0, None) and given_back(t), "a crash gives the terminal back")

    t = Terminal([str(source)], env=env)
    t.settle()
    t.send("iRECOVER_ME "); t.settle()
    os.kill(t.process.pid, signal.SIGHUP)
    check(t.end() == 1, "SIGHUP ends the process cleanly")
    rec_files = list((dir / "state" / "tzt" / "recovery").glob("*.tzt"))
    check(
        len(rec_files) == 1
        and (rec_files[0].stat().st_mode & 0o777) == 0o600
        and "RECOVER_ME " in rec_files[0].read_text(),
        "SIGHUP writes a 0600 recovery file for unsaved changes",
    )

    t = Terminal([str(source)], env=env)
    t.settle()
    os.close(t.slave); os.close(t.master)
    try:
        ended = t.process.wait(3) is not None
    except subprocess.TimeoutExpired:
        ended = False
        t.process.kill()
    check(ended, "a closed terminal ends the process")

    if sys.platform == "darwin":
        image, full = dir / "small.dmg", dir / "full"
        subprocess.run(["hdiutil", "create", "-size", "3m", "-fs", "HFS+", "-volname", "tzt", str(image)], check=True, capture_output=True)
        subprocess.run(["hdiutil", "attach", "-nobrowse", "-mountpoint", str(full), str(image)], check=True, capture_output=True)
        try:
            (full / "f").write_text("keep me\n")
            try:
                (full / "filler").write_bytes(b"x" * (4 << 20))
            except OSError:
                pass
            with open(full / "filler", "ab", buffering=0) as rest:
                try:
                    while rest.write(b"x" * 512): pass
                except OSError:
                    pass
            t = Terminal([str(full / "f")], env=env)
            t.settle()
            t.send("yy9999p"); t.settle(); t.send(":w\r"); t.settle(0.5)
            check("No space left" in t.screen()[-1], "a full disk is reported")
            check((full / "f").read_text() == "keep me\n" and not list(full.glob(".tzt-*")), "and the file is as it was")
            t.send(":q!\r"); t.end()
        finally:
            subprocess.run(["hdiutil", "detach", "-force", str(full)], check=True, capture_output=True)

    piped = subprocess.run([BINARY], stdin=subprocess.DEVNULL, capture_output=True)
    check(piped.returncode == 1 and b"needs a terminal" in piped.stderr, "without a terminal it says so")
    about = subprocess.run([BINARY, "--version"], stdin=subprocess.DEVNULL, capture_output=True, text=True)
    check(about.returncode == 0 and re.fullmatch(r"tzt (dev|v\d)\S*\n", about.stdout), "but which version it is")

    # Startup: from the new process to a frame with the file's text in it.
    starts, spawns = [], []
    for _ in range(20):
        t = Terminal([str(source)], env=env)
        while b"line_0" in t.raw or t.frame(1.0):
            if b"line_0" in t.raw:
                break
        starts.append((time.perf_counter() - t.spawned) * 1000)
        spawns.append((t.spawned - t.started) * 1000)
        t.send(":q!\r"); t.end(); os.close(t.slave); os.close(t.master)
    typical = statistics.median(starts)
    check_time(typical, STARTUP_MS, f"startup to the file on screen: median {typical:.1f} ms, worst {max(starts):.1f} (budget {STARTUP_MS}); spawning took {statistics.median(spawns):.1f}")

    # The same with a session that comes back by itself: two panes and more behind.
    desk = dir / "desk"
    desk.mkdir()
    for i in range(10):
        (desk / f"f{i}").write_text(source.read_text())
    on = dir / "session-on"
    on.write_text("set session on\n")
    with_session = {**env, "TZT_CONFIG": str(on)}
    t = Terminal([], env=with_session, cwd=desk)
    t.settle()
    for i in range(10):
        t.send(f":e f{i}\r"); t.settle(0.05)
    t.send(":vsp f3\r"); t.settle()
    t.send(":q!\r")
    check(t.end() == 0 and len(list((dir / "state" / "tzt" / "session").glob("*.session"))) > 0, "leaving saves the session")
    starts = []
    for _ in range(20):
        t = Terminal([], env=with_session, cwd=desk)
        while b"line_0" in t.raw or t.frame(1.0):
            if b"line_0" in t.raw:
                break
        starts.append((time.perf_counter() - t.spawned) * 1000)
        t.settle(0.05)
        t.send(":q!\r"); t.end(); os.close(t.slave); os.close(t.master)
    typical = statistics.median(starts)
    check_time(typical, STARTUP_MS, f"startup to a session on screen: median {typical:.1f} ms, worst {max(starts):.1f} (budget {STARTUP_MS})")

    # Keys: from write() to the end of the frame that answers it.
    t = Terminal([str(source)], rows=50, columns=160, env=env)
    t.settle(0.3)
    def measure(what, keys, shows={}):
        """shows: what the frame has that answers a key, where others come too.
        Without pauses, as a processor that rested is slow at first."""
        took = []
        for key in keys:
            start, sent = time.perf_counter(), len(t.raw)
            t.send(key)
            answered = t.frame(1.0)
            while answered and shows.get(key, b"") not in t.raw[sent:]:
                answered = t.frame(1.0)
            if not answered:
                break
            took.append((time.perf_counter() - start) * 1000)
        took.sort()
        p99 = took[int(len(took) * 0.99)] if len(took) == len(keys) else float("inf")
        check_time(p99, KEY_P99_MS, f"{what}: median {statistics.median(took or [0]):.2f} ms, p99 {p99:.2f} (budget {KEY_P99_MS}), {len(took)}/{len(keys)} answered")
    measure("moving down", ["j"] * 1000)
    measure("half pages", ["\x04"] * 300)
    t.send("i"); t.frame()
    measure("typing", list("the quick brown fox jumps ") * 40)
    usage = lambda: float(subprocess.run(["/bin/ps", "-o", "time=", "-p", str(t.process.pid)], capture_output=True, text=True).stdout.strip().replace(":", " ").split()[-1])
    t.settle()
    a = usage(); time.sleep(1.5); b = usage()
    check(a == b and not t.read(0), "nothing runs while nothing happens")
    t.send("\x1b"); t.settle(); t.send(":q!\r"); t.end()

    # A Markdown file as long as those that are shown with a form.
    notes = work / "notes.md"
    part = "## Part\n\nSome **words** with `code` and a [link](x.md).\n\n- one\n- two\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```python\nx = 1\n```\n\n"
    diagram = "```mermaid\ngraph TD\nA[Start] --> B{Ok?}\nB -->|no| A\nB -->|yes| C\n```\n\n"
    notes.write_text("# Notes\n\n" + diagram + part * (60_000 // len(part)))
    t = Terminal([str(notes)], rows=50, columns=160, env=env)
    t.settle(0.3)
    shown = "\n".join(t.screen())
    check("┌───┬───┐" in shown and "│ Start │" in shown, "Markdown is shown with a form, and its diagram drawn")
    measure("moving down in Markdown", ["j"] * 300)
    t.send("o"); t.frame()
    measure("typing in Markdown", list("the *quick* fox ") * 20)
    t.send("\x1b"); t.settle(); t.send(":q!\r"); t.end()

    # Pictures, read by a process of their own; a damaged one costs only itself.
    def png(width, height, pixel):
        chunk = lambda kind, data: struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
        rows = b"".join(b"\0" + pixel * width for _ in range(height))
        return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
                + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))
    (work / "red.png").write_bytes(png(600, 400, b"\xff\0\0"))
    (work / "bad.png").write_bytes(png(600, 400, b"\xff\0\0")[:-60])
    album = work / "album.md"
    album.write_text("top\n\n![red](red.png)\n\n![bad](bad.png)\n\nend\n")
    t = Terminal([str(album)], rows=50, columns=100, env=env)
    t.settle(0.5)
    shown = "\n".join(t.screen())
    check("▣ red\n" in shown and "▣ bad · damaged" in shown and b"48;5;196" in t.raw, "a picture is shown in cells, and a damaged one named")
    check(b"\x1b[>0q" in t.raw and b"\x1b_G" not in t.raw, "a terminal that does not answer gets no pixels")
    t.send("\x1bP>|XTerm(380)\x1b\\\x1b[?64;1c"); t.settle()
    check(b"\x1b_G" not in t.raw and "\n".join(t.screen()).count("▣") == 2, "nor does one that is not known")
    t.send(":q\r")
    check(t.end() == 0 and b"\x1b_G" not in t.raw and given_back(t), "and nothing is taken back")

    t = Terminal([str(album)], rows=50, columns=100, env=env)
    t.settle(0.5)
    t.send("\x1bP>|ghostty 1.2.0\x1b"); time.sleep(0.05); t.send("\\\x1b[?62;22c"); t.settle()
    t.send("\x1b_Gi=1;OK\x1b\\\x1b[?62;22c"); t.settle(0.5)
    sent = re.findall(rb"\x1b_G([^;\x1b]*);([^\x1b]*)\x1b\\", bytes(t.raw))[1:]
    about = dict(part.split(b"=") for part in sent[0][0].split(b","))
    pixels = base64.b64decode(b"".join(data for _, data in sent))
    check(len(pixels) == int(about[b"s"]) * int(about[b"v"]) * 4 and pixels[:4] == b"\xff\0\0\xff"
          and all(len(data) <= 4096 for _, data in sent) and [k[-1:] for k, _ in sent] == [b"1"] * (len(sent) - 1) + [b"0"],
          "a terminal that shows pixels gets all of them, in parts")
    shown = "\n".join(t.screen())
    check(shown.count("\U0010eeee") == int(about[b"c"]) * int(about[b"r"]) and b"38;5;" + about[b"i"] in t.raw
          and "album.md" in shown and "NORMAL" in shown, "and the text that says where")
    t.send(":q\r")
    check(t.end() == 0 and b"a=d,d=I,q=2,i=" + about[b"i"] in t.raw and given_back(t), "leaving takes them back")

    # The same budget where editors usually give up: one line of 10 MB.
    long_line = work / "long"
    long_line.write_text("word (paren) " * 800_000)
    t = Terminal([str(long_line)], rows=50, columns=160, env=env)
    t.settle(0.3)
    measure("ends of a 10 MB line", ["$", "0"] * 500)
    t.send("$"); t.settle(); t.send("i"); t.settle()
    measure("typing in a 10 MB line", list("hello world ") * 20)
    t.send("\x1b"); t.settle(); t.send(":q!\r"); t.end()

    # Conversations with an agent that has much of everything.
    (work / "agent.py").write_text(AGENT)
    with_agent = dir / "with-agent"
    with_agent.write_text(f"agent demo {sys.executable} {work / 'agent.py'}\n")
    t = Terminal([str(source)], rows=50, columns=160, env={**env, "TZT_CONFIG": str(with_agent)}, cwd=work)
    t.settle(0.3)
    t.send(":agent-resume demo old\r"); t.settle(1.0)
    shown = "\n".join(t.screen())
    check("┌───┬───┐" in shown and "Large · Ask" in shown, "an earlier conversation is told again, with a form")
    t.send("i"); t.frame(); t.settle()
    measure("typing below a long conversation", list("the *quick* fox ") * 40)
    t.send("\x1b"); t.settle()
    measure("moving up in a long conversation", ["k"] * 300)
    t.send(":agent-new\r"); t.settle(0.5)
    t.send("i"); t.settle()
    measure("choosing among 200 commands of an agent", ["/", "c", "7", "\x7f", "\x7f", "\x7f"] * 40)
    t.send("/"); t.settle()
    check("/command199" in "\n".join(t.screen()) or "/command0" in "\n".join(t.screen()), "and they are offered")
    t.send("\x7f"); t.settle(); t.send("\x1b"); t.settle()
    t.send(f":e {source}\r"); t.settle()
    settings, conversations, escape = "\x07m", "\x07l", "\x1b[27u"
    shows = {settings: b"Model 1", conversations: b"Talk 1", escape: b"comment"}
    measure("opening and leaving 200 settings", [settings, escape] * 250, shows)
    measure("opening and leaving a list of 200 conversations", [conversations, escape] * 250, shows)
    t.send(conversations); t.settle()
    measure("moving down in the list", ["j"] * 150)
    t.send(escape); t.settle()
    t.send(":agent demo#2\r"); t.settle(); t.send("Gogo on\x1b"); t.settle(); t.send(":w\r"); t.settle(0.005)
    t.send(f":e {source}\r"); t.frame(); t.send("o"); t.frame()
    measure("typing while an agent answers", list("öüä") * 100, {key: key.encode() for key in "öüä"})
    check("1 answering" in "\n".join(t.screen()), "which it still does")
    t.send("\x1b"); t.settle(0.03); t.send(":q!\r")
    check(t.end() == 0, "leaving ends the agents")

    # A login that needs the terminal gets it, and gives it back.
    t = Terminal([str(source)], env={**env, "TZT_CONFIG": str(with_agent)}, cwd=work, signals=True)
    t.settle(); t.send(":agent\r"); t.settle(0.5)
    t.send(":agent-login bad\r"); t.settle(); t.send("G\r"); t.settle(0.5)
    check("Who are you?" in "\n".join(t.screen()) and termios.tcgetattr(t.slave)[3] & termios.ECHO, "a login gets the terminal")
    t.send("me\r"); t.settle(0.5)
    check("exit code 3" in t.screen()[-1], "one that fails is told")
    t.send(":agent-login bad\r"); t.settle(); t.send("G\r"); t.settle(0.5)
    t.send("crash\r"); t.settle(0.5)
    check("signal 9" in t.screen()[-1], "so is one that crashes, with the terminal raw")
    t.send(":agent-login good\r"); t.settle(); t.send("G\r"); t.settle(0.5)
    t.send("\x03"); t.settle(0.5)
    check("did not log in" in t.screen()[-1] and t.process.poll() is None, "Ctrl-c ends the login alone")
    t.send(":agent-login good\r"); t.settle(); t.send("G\r"); t.settle(0.5)
    t.send("you\r"); t.settle(1.0)
    check("has logged in" in t.screen()[-1] and (work / "login").read_text() == "you tester True", "one that is done starts the agent anew")
    t.send("Gotyped\x1b"); t.settle()
    check("typed" in "\n".join(t.screen()), "and the keys belong to the editor again")
    t.send(":q!\r")
    check(t.end() == 0 and given_back(t), "and leaving gives the terminal back")
    t = Terminal([str(source)], env={**env, "TZT_CONFIG": str(with_agent)}, cwd=work, signals=True)
    t.settle(); t.send(":agent\r"); t.settle(0.5)
    t.send(":agent-login good\r"); t.settle(); t.send("G\r"); t.settle(0.5)
    os.kill(t.process.pid, signal.SIGTERM)
    check(t.end() is not None and given_back(t), "a signal to end is heard during a login")

print(f"{len(failures)} failed")
sys.exit(1 if failures else 0)
