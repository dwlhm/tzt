#!/usr/bin/env python3
"""Asks Neovim what every line of cases.tsv does and writes expected.tsv.

Run it again only when cases.tsv changes; the tests read the recorded answers.
"""
import json, os, pathlib, subprocess, tempfile

DIR = pathlib.Path(__file__).resolve().parent.parent / "packages/features/vim/tests"

LUA = r"""
vim.o.shiftwidth = 0; vim.o.startofline = false; vim.o.swapfile = false; vim.o.fixeol = false
vim.o.ignorecase = true; vim.o.smartcase = true; vim.o.incsearch = false
vim.cmd('filetype off'); vim.o.filetype = ''
local dir, out = vim.env.ORACLE, {}
for i, c in ipairs(vim.json.decode(table.concat(vim.fn.readfile(dir .. '/in.json'), '\n'))) do
  local path = dir .. '/' .. i
  local f = io.open(path, 'wb'); f:write(c[1]); f:close()
  vim.cmd('silent edit! ' .. path)
  vim.fn.cursor(1, 1)
  vim.api.nvim_feedkeys(c[2], 'ntx', false)
  local at = math.max(vim.fn.line2byte('.') + vim.fn.col('.') - 2, 0)
  vim.cmd('silent write!')
  f = io.open(path, 'rb'); local text = f:read('*a'); f:close()
  out[i] = { text, at }
end
vim.fn.writefile({ vim.json.encode(out) }, dir .. '/out.json')
vim.cmd('qa!')
"""


def unescape(s):
    s, out, i = s.replace("\\e", "\\x1b"), "", 0
    while i < len(s):
        size = {"x": 4, "u": 6}.get(s[i + 1], 2) if s[i] == "\\" else 1
        out += s[i:i + size].encode().decode("unicode_escape") if size > 1 else s[i]
        i += size
    return out


cases = [l.split("\t") for l in (DIR / "cases.tsv").read_text().splitlines() if l and l[0] != "#"]
with tempfile.TemporaryDirectory() as name:
    tmp = pathlib.Path(name)
    (tmp / "in.json").write_text(json.dumps([[unescape(b), unescape(k)] for b, k in cases]))
    (tmp / "oracle.lua").write_text(LUA)
    subprocess.run(["nvim", "--clean", "--headless", "-n", "-i", "NONE", "-S", str(tmp / "oracle.lua")],
                   env={**os.environ, "ORACLE": name}, stdin=subprocess.DEVNULL, timeout=30, check=True)
    answers = json.loads((tmp / "out.json").read_text())
show = lambda s: s.replace("\\", "\\\\").replace("\n", "\\n").replace("\t", "\\t")
(DIR / "expected.tsv").write_text("".join(f"{b}\t{k}\t{show(t)}\t{at}\n" for (b, k), (t, at) in zip(cases, answers, strict=True)))
print(len(cases), "cases")
