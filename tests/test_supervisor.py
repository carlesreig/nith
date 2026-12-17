#!/usr/bin/env python3
import errno
import fcntl
import os
import pty
import re
import select
import signal
import struct
import subprocess
import sys
import termios
import time
from pathlib import Path


root, tmp = map(Path, sys.argv[1:])


def visible_screen(data):
    lines = [""]
    row = col = 0
    text = data.decode(errors="replace")
    i = 0
    while i < len(text):
        if text[i] == "\x1b":
            match = re.match(r"\x1b\[([0-9;?]*)([A-Za-z])", text[i:])
            if match:
                args, command = match.groups()
                if command == "A":
                    row = max(0, row - int(args or "1"))
                elif command == "J":
                    lines[row] = lines[row][:col]
                    del lines[row + 1:]
                elif command == "K":
                    lines[row] = lines[row][:col]
                i += len(match.group())
                continue
        char = text[i]
        if char == "\r":
            col = 0
        elif char == "\n":
            row += 1
            while len(lines) <= row:
                lines.append("")
        elif ord(char) >= 32:
            lines[row] = lines[row][:col].ljust(col) + char + lines[row][col + 1:]
            col += 1
        i += 1
    return "\n".join(lines)


def run(mode, silent):
    work = tmp / f"{mode}-interactive"
    work.mkdir()
    ticks = work / "ticks"
    katana_pid = work / "katana.pid"
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(work)
        os.environ.update(
            MOCK_SLOW_KATANA="1",
            MOCK_KATANA_TICKS=str(ticks),
            MOCK_KATANA_PID=str(katana_pid),
            MOCK_SILENT_KATANA="1" if silent else "0",
            MOCK_KATANA_MESSAGE="1",
        )
        os.execvp("bash", ["bash", str(root / f"{mode}_recon.sh")])

    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 80, 0, 0))
    output = bytearray()

    def wait_for(predicate, description, timeout=8):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            ready, _, _ = select.select([fd], [], [], 0.1)
            if ready:
                try:
                    output.extend(os.read(fd, 65536))
                except OSError as exc:
                    if exc.errno != errno.EIO:
                        raise
            if predicate():
                return
        raise AssertionError(f"{mode}: {description}\n{output.decode(errors='replace')}")

    def count():
        return len(ticks.read_text().splitlines()) if ticks.exists() else 0

    try:
        wait_for(lambda: b"Introdueix el domini" in output, "domain prompt missing")
        os.write(fd, b"example.invalid\n")
        wait_for(lambda: b"[p]: pausar | [r]: reprendre" in output,
                 "pause and resume controls missing")
        wait_for(lambda: count() >= 2, "crawler did not start")
        if silent:
            old_time = time.time() - 3600
            for result in (work / "recon_example_invalid").iterdir():
                if result.is_file():
                    os.utime(result, (old_time, old_time))
        os.write(fd, b"p")
        wait_for(lambda: b"Recon pausat" in output, "pause not confirmed")
        time.sleep(0.3)
        paused_count = count()
        time.sleep(1.5)
        assert count() == paused_count, f"{mode}: crawler continued while paused"
        os.write(fd, b"r")
        wait_for(lambda: b"Recon repr" in output, "resume not confirmed")
        wait_for(lambda: count() > paused_count, "crawler did not resume")
        wait_for(lambda: b"[Activitat] Processos:" in output, "activity update missing", 13)
        assert b"CPU " in output
        if silent:
            wait_for(lambda: b"Cap fitxer de resultats actualitzat" in output,
                     "missing warning about absent output")
            os.write(fd, b"\x03")
            wait_for(lambda: os.waitid(os.P_PID, pid, os.WEXITED | os.WNOHANG | os.WNOWAIT) is not None,
                     "supervisor did not exit after Ctrl+C")
            expected_status = 130
        else:
            wait_for(lambda: b"endpoints_raw_example_invalid.txt" in output,
                     "crawler output not reported")
            wait_for(lambda: "[Última línia]".encode() in output,
                     "last output line missing")
            wait_for(lambda: output.count(b"Sense canvis al fitxer") >= 3,
                     "second activity update missing", 13)
            screen = visible_screen(output)
            assert screen.count("[Activitat] Processos:") == 1, screen
            assert screen.count("[Última línia]") == 1, screen
            assert "mock crawler warning" in screen, screen
            assert "[Pas 3/7]" in screen, screen
            os.write(fd, b"p")
            wait_for(lambda: output.count(b"Recon pausat") == 2,
                     "second pause not confirmed")
            assert "[Activitat] Processos:" not in visible_screen(output)
            os.write(fd, b"r")
            wait_for(lambda: b"Recon completat" in output, "final output missing", 20)
            wait_for(lambda: b"Vols enviar els resultats" in output, "upload prompt missing")
            os.write(fd, b"n\n")
            wait_for(lambda: os.waitid(os.P_PID, pid, os.WEXITED | os.WNOHANG | os.WNOWAIT) is not None,
                     "supervisor did not finish")
            assert "[Activitat] Processos:" not in visible_screen(output)
            expected_status = 0
        _, status = os.waitpid(pid, 0)
        pid = None
        assert os.waitstatus_to_exitcode(status) == expected_status, f"{mode}: unexpected exit status"
        crawler_pid = int(katana_pid.read_text())
        try:
            os.kill(crawler_pid, 0)
        except ProcessLookupError:
            pass
        else:
            raise AssertionError(f"{mode}: crawler survived Ctrl+C")
        state_name = ".recon_state" if mode == "active" else ".recon_state_legacy"
        step = "STEP3_CRAWL" if mode == "active" else "STEP3_JS"
        expected_step = "pending" if silent else "done"
        assert f"{step}={expected_step}" in (work / "recon_example_invalid" / state_name).read_text()
    finally:
        if pid is not None:
            os.kill(pid, signal.SIGTERM)
            os.waitpid(pid, 0)
        os.close(fd)


run("active", False)
run("legacy", True)


def run_skip(mode, paused):
    work = tmp / f"{mode}-skip"
    work.mkdir()
    ticks = work / "ticks"
    katana_pid = work / "katana.pid"
    child_pid = work / "child.pid"
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(work)
        os.environ.update(
            MOCK_SLOW_KATANA="1",
            MOCK_KATANA_TICKS=str(ticks),
            MOCK_KATANA_PID=str(katana_pid),
            MOCK_IGNORE_TERM="1" if paused else "0",
            MOCK_CHILD_PID=str(child_pid),
        )
        os.execvp("bash", ["bash", str(root / f"{mode}_recon.sh")])

    output = bytearray()

    def wait_for(predicate, description, timeout=12):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            ready, _, _ = select.select([fd], [], [], 0.1)
            if ready:
                try:
                    output.extend(os.read(fd, 65536))
                except OSError as exc:
                    if exc.errno != errno.EIO:
                        raise
            if predicate():
                return
        raise AssertionError(f"{mode}: {description}\n{output.decode(errors='replace')}")

    try:
        wait_for(lambda: b"Introdueix el domini" in output, "domain prompt missing")
        os.write(fd, b"example.invalid\n")
        wait_for(lambda: ticks.exists() and len(ticks.read_text().splitlines()) >= 2,
                 "crawler did not start")
        crawler_pid = int(katana_pid.read_text())
        if paused:
            os.write(fd, b"p")
            wait_for(lambda: b"Recon pausat" in output, "pause not confirmed")
        os.write(fd, b"S" if paused else b"s")
        wait_for(lambda: b"Pas 3 saltat" in output, "skip not confirmed")
        wait_for(lambda: b"[Pas 4/7]" in output, "next step did not start")
        try:
            os.kill(crawler_pid, 0)
        except ProcessLookupError:
            pass
        else:
            raise AssertionError(f"{mode}: crawler survived skip")
        if paused:
            child_stat = Path(f"/proc/{int(child_pid.read_text())}/stat")
            assert not child_stat.exists() or child_stat.read_text().split()[2] == "Z", \
                f"{mode}: crawler child survived skip"
        wait_for(lambda: b"Vols enviar els resultats" in output, "upload prompt missing")
        assert b"resultats poden ser parcials" in output
        os.write(fd, b"n\n")
        wait_for(lambda: os.waitid(os.P_PID, pid, os.WEXITED | os.WNOHANG | os.WNOWAIT) is not None,
                 "supervisor did not finish")
        _, status = os.waitpid(pid, 0)
        pid = None
        assert os.waitstatus_to_exitcode(status) == 0
        state_name = ".recon_state" if mode == "active" else ".recon_state_legacy"
        step = "STEP3_CRAWL" if mode == "active" else "STEP3_JS"
        state = work / "recon_example_invalid" / state_name
        assert f"{step}=pending" in state.read_text()
        partial = ("endpoints_raw_example_invalid.txt" if mode == "active"
                   else "js_endpoints_raw.txt")
        assert (work / "recon_example_invalid" / partial).exists()

        result = subprocess.run(
            ["bash", str(root / f"{mode}_recon.sh")], cwd=work,
            input="example.invalid\n", text=True, capture_output=True, timeout=15,
        )
        assert result.returncode == 0, result.stdout + result.stderr
        assert f"{step}=done" in state.read_text()
    finally:
        if pid is not None:
            os.kill(pid, signal.SIGTERM)
            os.waitpid(pid, 0)
        os.close(fd)


run_skip("active", False)
run_skip("legacy", True)


def run_skip_pending_commands():
    work = tmp / "legacy-skip-collect"
    work.mkdir()
    calls = work / "calls"
    gau_pid = work / "gau.pid"
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(work)
        os.environ.update(MOCK_LOG=str(calls), MOCK_SLOW_GAU="1", MOCK_GAU_PID=str(gau_pid))
        os.execvp("bash", ["bash", str(root / "legacy_recon.sh")])

    output = bytearray()

    def wait_for(predicate, description):
        deadline = time.monotonic() + 12
        while time.monotonic() < deadline:
            ready, _, _ = select.select([fd], [], [], 0.1)
            if ready:
                try:
                    output.extend(os.read(fd, 65536))
                except OSError as exc:
                    if exc.errno != errno.EIO:
                        raise
            if predicate():
                return
        raise AssertionError(f"{description}\n{output.decode(errors='replace')}")

    try:
        wait_for(lambda: b"Introdueix el domini" in output, "domain prompt missing")
        os.write(fd, b"example.invalid\n")
        wait_for(gau_pid.exists, "gau did not start")
        os.write(fd, b"s")
        wait_for(lambda: b"[Pas 2/7]" in output, "next step did not start")
        assert not any(line.startswith("waybackurls ") for line in calls.read_text().splitlines())
        state = work / "recon_example_invalid" / ".recon_state_legacy"
        assert "STEP1_COLLECT=pending" in state.read_text()
        wait_for(lambda: b"Vols enviar els resultats" in output or
                 os.waitid(os.P_PID, pid, os.WEXITED | os.WNOHANG | os.WNOWAIT) is not None,
                 "supervisor neither prompted nor exited")
        if b"Vols enviar els resultats" in output:
            os.write(fd, b"n\n")
        wait_for(lambda: os.waitid(os.P_PID, pid, os.WEXITED | os.WNOHANG | os.WNOWAIT) is not None,
                 "supervisor did not finish")
        os.waitpid(pid, 0)
        pid = None
    finally:
        if pid is not None:
            os.kill(pid, signal.SIGTERM)
            os.waitpid(pid, 0)
        os.close(fd)


run_skip_pending_commands()


def run_upload(mode):
    work = tmp / f"{mode}-upload"
    results = work / "recon_example_invalid"
    results.mkdir(parents=True)
    original = results / "large result.txt"
    original.write_bytes(b"x" * 1048577)
    uploaded = work / "uploaded"
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(work)
        os.environ.update(NITH_RCLONE_REMOTE="drive:NitH", MOCK_RCLONE_OUTPUT=str(uploaded))
        os.execvp("bash", ["bash", str(root / f"{mode}_recon.sh")])

    output = bytearray()

    def wait_for(predicate, description):
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            ready, _, _ = select.select([fd], [], [], 0.1)
            if ready:
                try:
                    output.extend(os.read(fd, 65536))
                except OSError as exc:
                    if exc.errno != errno.EIO:
                        raise
            if predicate():
                return
        raise AssertionError(f"{mode}: {description}\n{output.decode(errors='replace')}")

    try:
        wait_for(lambda: b"Introdueix el domini" in output, "domain prompt missing")
        os.write(fd, b"example.invalid\n")
        wait_for(lambda: b"Vols enviar els resultats" in output, "upload prompt missing")
        assert b"drive:NitH/recon_example_invalid" in output
        os.write(fd, b"s\n")
        wait_for(lambda: os.waitid(os.P_PID, pid, os.WEXITED | os.WNOHANG | os.WNOWAIT) is not None,
                 "upload did not finish")
        _, status = os.waitpid(pid, 0)
        pid = None
        assert os.waitstatus_to_exitcode(status) == 0, output.decode(errors="replace")
        assert original.exists()
        assert (uploaded / "large result.txt.gz").exists()
    finally:
        if pid is not None:
            os.kill(pid, signal.SIGTERM)
            os.waitpid(pid, 0)
        os.close(fd)


run_upload("active")
run_upload("legacy")
