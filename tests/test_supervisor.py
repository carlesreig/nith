#!/usr/bin/env python3
import errno
import os
import pty
import select
import signal
import sys
import time
from pathlib import Path


root, tmp = map(Path, sys.argv[1:])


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
        )
        os.execvp("bash", ["bash", str(root / f"{mode}_recon.sh")])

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
        else:
            wait_for(lambda: b"endpoints_raw_example_invalid.txt" in output,
                     "crawler output not reported")
            wait_for(lambda: "[Última línia]".encode() in output,
                     "last output line missing")
        os.write(fd, b"\x03")
        wait_for(lambda: os.waitid(os.P_PID, pid, os.WEXITED | os.WNOHANG | os.WNOWAIT) is not None,
                 "supervisor did not exit after Ctrl+C")
        _, status = os.waitpid(pid, 0)
        pid = None
        assert os.waitstatus_to_exitcode(status) == 130, f"{mode}: unexpected Ctrl+C status"
        crawler_pid = int(katana_pid.read_text())
        try:
            os.kill(crawler_pid, 0)
        except ProcessLookupError:
            pass
        else:
            raise AssertionError(f"{mode}: crawler survived Ctrl+C")
        state_name = ".recon_state" if mode == "active" else ".recon_state_legacy"
        step = "STEP3_CRAWL" if mode == "active" else "STEP3_JS"
        assert f"{step}=pending" in (work / "recon_example_invalid" / state_name).read_text()
    finally:
        if pid is not None:
            os.kill(pid, signal.SIGTERM)
            os.waitpid(pid, 0)
        os.close(fd)


run("active", False)
run("legacy", True)
