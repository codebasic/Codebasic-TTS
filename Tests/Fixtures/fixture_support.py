"""Shared build, environment and signing for the manual integration fixtures.

Every fixture compiles its app/server and helper with `-D TTS_FIXTURE_HOME`.
That build takes its home from `TTS_TEST_HOME` (the product never reads a path
from the environment) and keeps sockets relative to the fixture root, so nothing
reaches the user's Application Support, agent keys or the installed app's
/private/tmp socket directory. Fixture builds also carry a fixture identity, never
the product bundle ID.
"""

import os
from pathlib import Path
import subprocess

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
SOURCES = REPO / "Sources"
BUILD = Path(os.environ.get("TTS_BUILD_DIR", REPO / "build")).resolve()

# Must match TTSRuntime.productionAppID under TTS_FIXTURE_HOME.
APP_ID = "com.codebasic.tts.fixture.receiver"
HELPER_ID = APP_ID + ".agent-helper"
PREVIEW_APP_ID = APP_ID + ".preview"
FLAGS = ["-D", "TTS_FIXTURE_HOME"]

# A certificate signature is needed only where the code under test pins a
# certificate leaf (agent peer checks, registered agent hosts, the instruction
# adapter's signer pin). Ad-hoc signing cannot produce a leaf. Everything else
# is signed ad hoc. Override with CODESIGN_IDENTITY.
CERT_IDENTITY = os.environ.get("CODESIGN_IDENTITY", "Codebasic TTS Local")


def sdk():
    return subprocess.check_output(["/usr/bin/xcrun", "--sdk", "macosx26.5", "--show-sdk-path"], text=True).strip()


def home(root):
    """The fixture's own home; created on first use."""
    path = Path(root) / "home"
    path.mkdir(mode=0o700, exist_ok=True)
    return path


def env(root, **extra):
    """Environment for fixture processes: home and temp stay under `root`."""
    fixture_home = home(root)
    return {"PATH": "/usr/bin:/bin", "HOME": str(fixture_home), "TTS_TEST_HOME": str(fixture_home),
            "TMPDIR": str(root), **extra}


def compile_env(root, cache):
    return {**env(root), "SDKROOT": sdk(), "CLANG_MODULE_CACHE_PATH": str(cache)}


def sign(path, identifier, certificate=False, runtime=True, entitlements=None):
    """Sign `path` with a fixture identifier: ad hoc, or with CERT_IDENTITY."""
    assert not identifier.startswith("com.seongjoo.SelectedTextTTS"), identifier
    arguments = ["/usr/bin/codesign", "--force", "--timestamp=none"]
    if runtime:
        arguments += ["--options", "runtime"]
    arguments += ["--sign", CERT_IDENTITY if certificate else "-", "--identifier", identifier]
    if entitlements:
        arguments += ["--entitlements", str(entitlements)]
    subprocess.run([*arguments, str(path)], check=True, timeout=60, stderr=subprocess.DEVNULL)
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(path)], check=True, timeout=30)


def approve(server, client):
    """Since per-app approval (#13), turning receipt on no longer pairs a new
    agent app: its request has to be approved, as the user would in the Agent tab.
    Approves `client`'s own pending request, found by its helper's PID (`client`
    is started through a launcher), and returns its status afterwards."""
    import json
    state = client.status()
    if state != "approval_required":
        return state
    helper = helper_pid(client.proc.pid)
    everything = json.loads(server("requests"))
    pending = [request for request in everything if request["pid"] == helper]
    assert len(pending) == 1, (helper, everything)
    assert server("approve " + pending[0]["id"]) == "ok"
    return client.status()


def helper_pid(launcher_pid, timeout=5.0):
    """The one child a registered agent host started: the helper itself.
    Tests that act on "the helper" must use this PID, not the launcher's."""
    import time
    deadline = time.monotonic() + timeout
    while True:
        found = subprocess.run(["/usr/bin/pgrep", "-P", str(launcher_pid)], capture_output=True, text=True).stdout.split()
        if len(found) == 1:
            return int(found[0])
        assert time.monotonic() < deadline, (launcher_pid, found)
        time.sleep(0.05)


def kill_helper(launcher, pid):
    """SIGKILL the helper `pid` (never its launcher) and confirm it died of it: the host
    reaps it and exits 71, its status for a child that did not exit normally."""
    import signal
    os.kill(pid, signal.SIGKILL)
    assert launcher.wait(timeout=8) == 71, launcher.returncode
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return
    raise AssertionError(f"helper {pid} still exists after SIGKILL")
