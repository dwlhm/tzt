#!/usr/bin/env python3
"""Checks the laws of docs/laws.md that can be read from the source.

usage: laws.py            check the source
       laws.py --prove    break each law in a copy and expect to be told
"""
import pathlib, re, shutil, sys, tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent

# Who may import whom. A package that is missing here is an error.
KERNEL = {"rope", "glyph", "layout", "buffer", "keys", "screen", "jobs"}
LAYERS = {
    "rope": set(),
    "jobs": set(),
    "disk": set(),
    "events": set(),
    "process": {"jobs", "disk", "events"},
    "watch": {"jobs", "disk", "events"},
    "rpc": {"process"},
    "keys": set(),
    "pattern": set(),
    "glyph": {"rope", "term:text/segment", "term:vt/unicode_width"},
    "screen": {"glyph", "term:vt/unicode_width"},
    "layout": {"rope", "glyph"},
    "buffer": {"rope"},
    "diff": {"rope"},
    "picture": set(),
    "editor": KERNEL,
    "markup": {"editor", "layout"},
    "host": {"editor", "keys", "term:pty"},
    "features/all": {"editor", "features/*"},
    "features/*": KERNEL - {"jobs", "screen"} | {"editor", "disk", "jobs", "pattern", "process", "watch", "diff", "rpc", "markup", "picture"},
    "testkit": {"editor", "keys", "rope", "features/all"},
    "src/tzt": {"editor", "host", "picture", "features/all"},
}
# What only some packages may touch at all.
RESERVED = {"core:thread": {"jobs"}, "term:pty": {"host"}}
# Words that would mean the kernel knows a feature.
FEATURE_WORDS = re.compile(r"\b(vim|S_ISDIR|S_ISREG|readdir|trash)\b", re.I)
SAME_SHAPE = 60

TOKEN = re.compile(r'"(?:\\.|[^"\\\n])*"|`[^`]*`|\'(?:\\.|[^\'\\])+\'|[A-Za-z_]\w*|\d[\w.]*|[^\s\w]')
COMMENT = re.compile(r"//[^\n]*|/\*.*?\*/", re.S)
KEYWORDS = set("proc struct enum union if else for in switch case return defer do when or_return or_break or_continue "
               "break continue nil true false import package using distinct".split())


def sources(root):
    for top in ("packages", "src"):
        for path in sorted((root / top).rglob("*.odin")):
            package = path.parent.relative_to(root / "packages" if top == "packages" else root).as_posix()
            yield package, path


def layer(package):
    if package in LAYERS:
        return package
    return "features/*" if re.fullmatch(r"features/[^/]+", package) else None


def architecture(root):
    for package, path in sources(root):
        if package.endswith("/tests"):
            continue
        name = path.relative_to(root)
        own = layer(package)
        if own is None:
            yield f"{name}: package {package} has no place in LAYERS"
            continue
        for wanted in re.findall(r'^\s*(?:foreign )?import\s+(?:\w+\s+)?"([^"]+)"', path.read_text(), re.M):
            if wanted in RESERVED and package not in RESERVED[wanted]:
                yield f"{name}: only {', '.join(RESERVED[wanted])} may import {wanted}"
            if not wanted.startswith(("tzt:", "term:")):
                continue
            target = wanted.removeprefix("tzt:")
            if target not in LAYERS[own] and layer(target) not in LAYERS[own]:
                yield f"{name}: {package} may not import {wanted}"


def flexibility(root):
    for package, path in sources(root):
        if package != "editor":
            continue
        for number, line in enumerate(path.read_text().splitlines(), 1):
            if found := FEATURE_WORDS.search(line):
                yield f"{path.relative_to(root)}:{number}: the kernel knows about {found[0]}"


def shape(path):
    """Tokens with their line; names and literals count only by kind."""
    text = COMMENT.sub(lambda m: "\n" * m[0].count("\n"), path.read_text())
    out = []
    for m in TOKEN.finditer(text):
        token = m[0]
        if token[0] in "\"`'" or token[0].isdigit():
            token = "literal"
        elif (token[0].isalpha() or token[0] == "_") and token not in KEYWORDS:
            token = "name"
        out.append((token, text.count("\n", 0, m.start()) + 1))
    return out


def repetition(root):
    seen = {}
    for package, path in sources(root):
        if package.endswith("/tests"):
            continue
        tokens = shape(path)
        skip = 0
        for i in range(len(tokens) - SAME_SHAPE):
            window = tuple(t for t, _ in tokens[i:i + SAME_SHAPE])
            if len(set(window)) < 8:
                continue  # a table of constants
            here = (path.relative_to(root), tokens[i][1])
            there = seen.setdefault(window, here + (i,))
            if there[0] == here[0] and i - there[2] < SAME_SHAPE:
                continue
            if i >= skip:
                yield f"{here[0]}:{here[1]}: same shape as {there[0]}:{there[1]}"
                skip = i + SAME_SHAPE


LAWS = {"architecture": architecture, "flexibility": flexibility, "repetition": repetition}

# One violation per law: a file and what to add to it.
VIOLATIONS = {
    "architecture": [("packages/rope/rope.odin", '\nimport "tzt:editor"\n'),
                     ("packages/features/ex/ex.odin", '\nimport "tzt:features/vim"\n'),
                     ("packages/features/file/file.odin", '\nimport "term:pty"\n')],
    "flexibility": [("packages/editor/editor.odin", "\nis_vim := false\nvim :: 1\n")],
    "repetition": [("packages/editor/hold.odin", "COPY packages/rope/rope.odin")],
}


def prove():
    unnoticed = 0
    for law, violations in VIOLATIONS.items():
        for name, added in violations:
            with tempfile.TemporaryDirectory() as tmp:
                root = pathlib.Path(tmp)
                for top in ("packages", "src"):
                    shutil.copytree(ROOT / top, root / top)
                if added.startswith("COPY "):
                    added = (root / added[5:]).read_text()[-3000:]
                with open(root / name, "a") as f:
                    f.write(added)
                found = list(LAWS[law](root))
            unnoticed += not found
            print(("noticed  " if found else "MISSED   ") + f"{law}: {found[0] if found else name}")
    return unnoticed


if __name__ == "__main__":
    if sys.argv[1:] == ["--prove"]:
        sys.exit(1 if prove() else 0)
    broken = [f"{law}: {problem}" for law, check in LAWS.items() for problem in check(ROOT)]
    print("\n".join(broken) or "laws hold")
    sys.exit(1 if broken else 0)
