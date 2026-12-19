"""Mac shortcuts through a real terminal.

Starts Neovim's TUI in a pseudo-terminal and types what iTerm2 sends: the
CSI-u escape sequences it is configured to send for Cmd-P, Cmd-Shift-P and
Cmd-Shift-O (see README), checking that the <D-p>, <D-S-p>/<D-P> and
<D-S-o>/<D-O> mappings fire and that Cmd-/
comments the line, and Esc-Delete for Option-Delete, checking that it deletes a
word and stays in insert mode.
Also <CR> and <Tab> accepting the autocomplete popup, which only opens for
typed keys.
This covers the Neovim half of the shortcuts; the iTerm2 key mappings
themselves need a manual check.

Run it through tests/run.sh, which sets up throwaway XDG directories.
Standard library only.
"""

import fcntl
import os
import pty
import select
import signal
import struct
import sys
import tempfile
import termios
import time

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

CASES = [
    ("Cmd-P", b"\x1b[112;9u", "aaron.quickopen", "open"),
    ("Cmd-Shift-P", b"\x1b[112;10u", "aaron.palette", "open"),
    ("Cmd-Shift-O", b"\x1b[111;10u", "aaron.quickopen", "document_symbols"),
]

# Esc-Delete is what iTerm2 sends by default; the CSI-u form is what it sends
# with "Report keys using CSI u" on.
WORD_DELETES = [
    ("Option-Delete", b"\x1b\x7f"),
    ("Option-Delete (CSI u)", b"\x1b[127;3u"),
]

# The popup offers only "foobar", so <Down> highlights it.
ACCEPTS = [
    ("Enter", [b"\r"]),
    ("Tab", [b"\t"]),
    ("Down, Enter", [b"\x1b[B", b"\r"]),
]


def drain(fd, seconds):
    """Read (and discard) terminal output for a while so Neovim never blocks."""
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        ready, _, _ = select.select([fd], [], [], 0.05)
        if ready:
            try:
                if not os.read(fd, 65536):
                    return
            except OSError:
                return


def run(args, keys, marker):
    """Type keys into Neovim and wait up to 5s for it to create marker."""
    pid, fd = pty.fork()
    if pid == 0:
        env = dict(os.environ, TERM="xterm-256color")
        os.execvpe("nvim", ["nvim", "-u", os.path.join(REPO, "init.lua"), *args], env)
    try:
        fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 100, 0, 0))
        drain(fd, 3.0)  # startup; terminal queries go unanswered and time out
        for chunk in keys:
            os.write(fd, chunk)
            drain(fd, 0.3)
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline and not os.path.exists(marker):
            drain(fd, 0.1)
        return os.path.exists(marker)
    finally:
        stop(pid, fd)


def fires(sequence, module, func, marker):
    stub = f"lua require('{module}').{func} = function() vim.fn.writefile({{'fired'}}, '{marker}') end"
    return run(["-c", stub], [sequence], marker)


def deletes_word(sequence, path):
    """The text left after typing "foo bar", the sequence, then "baz".

    Had the sequence left insert mode, "baz" would run as normal-mode commands.
    """
    if not run([path], [b"ifoo bar", sequence, b"baz", b"\x1b:w\r"], path):
        return None
    with open(path) as f:
        return f.read().rstrip("\n")


COMMENTS = [
    ("Cmd-/ (normal)", [b"\x1b[47;9u"]),
    ("Cmd-/ (visual)", [b"V", b"\x1b[47;9u", b"\x1b"]),
    ("Cmd-/ (insert)", [b"A", b"\x1b[47;9u", b"\x1b"]),
]


def comments_line(keys, path):
    """The text left after typing keys in a Lua file holding "foo"."""
    with open(path, "w") as f:
        f.write("foo\n")
    marker = path + ".done"
    if not run([path], [*keys, f":w | w {marker}\r".encode()], marker):
        return None
    with open(path) as f:
        return f.read().rstrip("\n")


def accepts(path, keys):
    """The second line after typing "foo", keys, then "x" and <CR> under "foobar".

    Keys should accept a completion item; the <CR> (no popup) makes a new line.
    """
    with open(path, "w") as f:
        f.write("foobar\n")
    done = path + ".done"
    typed = [b"Gofoo", *keys, b"x\r", b"\x1b:w " + done.encode() + b"\r"]
    if not run([path], typed, done):
        return None
    with open(done) as f:
        return f.read().split("\n")[1:3]


def stop(pid, fd):
    """Quit Neovim, escalating to SIGTERM and SIGKILL.

    Keep reading the terminal while waiting: macOS pty buffers are small, and a
    Neovim blocked writing its screen can't act on :qa! or a signal.
    """
    try:
        os.write(fd, b"\x1b\x1b:qa!\r")
    except OSError:
        pass
    for sig in (None, signal.SIGTERM, signal.SIGKILL):
        if sig is not None:
            try:
                os.kill(pid, sig)
            except ProcessLookupError:
                pass
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline:
            if os.waitpid(pid, os.WNOHANG)[0] == pid:
                os.close(fd)
                return
            drain(fd, 0.05)
            time.sleep(0.01)
        if sig is not None:
            print(f"      (nvim did not exit; sent {signal.Signals(sig).name})", flush=True)
    os.waitpid(pid, 0)
    os.close(fd)


def main():
    failures = 0
    with tempfile.TemporaryDirectory() as tmp:
        for name, sequence, module, func in CASES:
            marker = os.path.join(tmp, f"{module}.{func}")
            if fires(sequence, module, func, marker):
                print(f"ok    {name}: {sequence!r} reached the mapping", flush=True)
            else:
                failures += 1
                print(f"FAIL  {name}: {sequence!r} did not reach the mapping", flush=True)
        for i, (name, sequence) in enumerate(WORD_DELETES):
            text = deletes_word(sequence, os.path.join(tmp, f"word{i}.txt"))
            if text == "foo baz":
                print(f"ok    {name}: {sequence!r} deleted a word in insert mode", flush=True)
            else:
                failures += 1
                print(f"FAIL  {name}: {sequence!r} left {text!r}, not 'foo baz'", flush=True)
        for i, (name, keys) in enumerate(COMMENTS):
            text = comments_line(keys, os.path.join(tmp, f"comment{i}.lua"))
            if text == "-- foo":
                print(f"ok    {name}: commented the line", flush=True)
            else:
                failures += 1
                print(f"FAIL  {name}: left {text!r}, not '-- foo'", flush=True)
        for i, (name, keys) in enumerate(ACCEPTS):
            lines = accepts(os.path.join(tmp, f"accept{i}.txt"), keys)
            if lines == ["foobarx", ""]:
                print(f"ok    {name}: accepted the completion item", flush=True)
            else:
                failures += 1
                print(f"FAIL  {name}: left {lines!r}, not ['foobarx', '']", flush=True)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
