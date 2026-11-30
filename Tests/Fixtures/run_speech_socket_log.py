#!/usr/bin/env python3
"""One request through the real LocalSpeechSocket (stub handler, no audio) and its
[AGENT-SPEECH] log line: result, peer pid and length only, never the text.
Built with `-D TTS_FIXTURE_HOME`; the socket lives under a temporary root in build/.

  run_speech_socket_log.py                       requests, then checks the log itself
  run_speech_socket_log.py --check-log FILE PID  checks a captured log only

`log` refuses to run inside a sandbox. There the requests still run, but the log
check cannot: the script prints the peer PID and exits SKIPPED (3), never 0. The
check is then completed outside the sandbox with --check-log over the caller's own
`log stream --style compact` capture of the fixture subsystem; that mode only reads
the file. Exit 0 means the log lines were checked; 1 is a failure."""
import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import fixture_support as fs  # noqa: E402
from fixture_support import APP_ID, BUILD, SOURCES  # noqa: E402

TEXT = "합성 음성 요청 문장 테스트"


SKIPPED = 3


def check(lines, pid):
    """The two requests' lines from `pid`: result and length only, never the text."""
    lines = [line for line in lines if "[AGENT-SPEECH]" in line]
    mine = [line for line in lines if f"pid={pid} " in line]
    assert any("result=accepted" in line and f"len={len(TEXT)}" in line for line in mine), lines
    assert any("result=invalid" in line and "len=0" in line for line in mine), lines
    assert all(TEXT not in line and "합성" not in line and "speech-1" not in line for line in lines), lines
    print(mine[0].split("[AGENT-SPEECH]", 1)[1].strip())
    print(f"speech socket: a stub-handled request and an invalid one from pid {pid} each log result, pid and length only; no text")


if sys.argv[1:2] == ["--check-log"]:
    check(Path(sys.argv[2]).read_text(errors="replace").splitlines(), int(sys.argv[3]))
    sys.exit(0)


def request(path, payload):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
        client.settimeout(5)
        client.connect(path)
        client.sendall(payload + b"\n")
        return json.loads(client.makefile("rb").readline())["status"]


BUILD.mkdir(parents=True, exist_ok=True)
with tempfile.TemporaryDirectory(prefix="s", dir=BUILD) as temp:
    root = Path(temp)
    binary = root / "speech-probe"
    subprocess.run(["/usr/bin/swiftc", *fs.FLAGS, "-o", str(binary),
                    *map(str, [SOURCES / "Core/TTSRuntime.swift", SOURCES / "Core/TextSplitter.swift", SOURCES / "Core/Logging.swift",
                               SOURCES / "App/LocalSpeechSocket.swift", HERE / "LocalSpeechSocketProbe.swift"])],
                   check=True, timeout=300, env=fs.compile_env(root, BUILD / "module-cache"))
    fs.sign(binary, APP_ID)
    # Info lines are streamed, not stored, so watch them live.
    stream = subprocess.Popen(["/usr/bin/log", "stream", "--level", "info", "--style", "compact", "--predicate",
                               f'subsystem == "{APP_ID}" AND eventMessage CONTAINS "[AGENT-SPEECH]"'],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    time.sleep(2)
    probe = subprocess.Popen([str(binary)], cwd=root, env=fs.env(root), stdin=subprocess.PIPE,
                             stdout=subprocess.PIPE, text=True)
    try:
        assert probe.stdout.readline().strip() == "ready"
        previous = Path.cwd()
        os.chdir(root)   # the socket path is relative to the fixture root (sockaddr_un limit)
        try:
            path = "codebasic-tts-mcp-%d/s.sock" % os.getuid()
            assert request(path, json.dumps({"text": TEXT, "idempotency_key": "speech-1"}, ensure_ascii=False).encode()) == "accepted"
            assert request(path, b'{"text": "", "idempotency_key": "speech-2"}') == "invalid"
        finally:
            os.chdir(previous)
    finally:
        probe.stdin.write("quit\n"); probe.stdin.flush()
        probe.wait(timeout=5)
    time.sleep(1)
    stream.send_signal(signal.SIGINT)   # flushes the piped output; SIGTERM would lose it
    out, err = stream.communicate(timeout=10)
    if "sandboxed" in err:
        print(f"speech socket: accepted and invalid requests answered from pid {os.getpid()}")
        print(f"SKIPPED log line check: `log` cannot run while sandboxed; complete it outside with "
              f"--check-log <captured log> {os.getpid()}")
        sys.exit(SKIPPED)
    check(out.splitlines(), os.getpid())
