#!/usr/bin/env python3
"""Native signed CLI + app-side gate, offscreen/synthetic; all files in build/.

Built with `-D TTS_FIXTURE_HOME` (fixture identity, home and sockets under the root).
"""
import argparse
import json
import os
from pathlib import Path
import plistlib
import selectors
import socket
import shutil
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
sys.path.insert(0, str(HERE))
import fixture_support as fs  # noqa: E402
from fixture_support import APP_ID, BUILD, SOURCES  # noqa: E402
FIXTURE_SELECTOR = "66666666-6666-4666-8666-666666666666"


def read(proc):
    with selectors.DefaultSelector() as handles:
        handles.register(proc.stdout, selectors.EVENT_READ)
        if not handles.select(5):
            raise TimeoutError("fixture did not respond")
        line = proc.stdout.readline()
        if not line:
            raise RuntimeError(f"fixture exited unexpectedly ({proc.wait(timeout=3)}): {proc.stderr.read()}")
        return line.strip()


def write(proc, message):
    proc.stdin.write(message + "\n")
    proc.stdin.flush()


def stop(proc):
    if proc.poll() is None:
        proc.stdin.close()
        try:
            proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            proc.terminate()
            proc.wait(timeout=2)


def rpc(proc, method, params=None):
    msg = {"jsonrpc":"2.0", "id":1, "method":method}
    if params is not None:
        msg["params"] = params
    write(proc, json.dumps(msg, ensure_ascii=False))
    return json.loads(read(proc))["result"]


def call(proc, name, **kwargs):
    return rpc(proc, "tools/call", {"name":name, "arguments":kwargs})


def initialize(proc, server_name="codebasic-tts-agent"):
    res = rpc(proc, "initialize", {"protocolVersion":"2025-11-25", "capabilities":{}})
    assert res["serverInfo"]["name"] == server_name
    write(proc, '{"jsonrpc":"2.0","method":"notifications/initialized"}')
    assert {t["name"] for t in rpc(proc, "tools/list")["tools"]} == {"tts_agent_status","get_tts_submission_guide","get_tts_instructions","submit_explanation_draft","submit_tts_draft"}


def command(proc, instruction):
    write(proc, instruction)
    return read(proc)


def message(result):
    return result["content"][0]["text"]


def main(preview):
    app_id = APP_ID + ".preview" if preview else APP_ID
    server_name = "codebasic-tts-agent-preview" if preview else "codebasic-tts-agent"
    display_name = "Codebasic TTS Preview" if preview else "Codebasic TTS"
    ipc = ("codebasic-tts-preview-mcp-" if preview else "codebasic-tts-mcp-") + str(os.getuid())
    BUILD.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="v", dir=BUILD) as temp:
        root = Path(temp)
        helper_src = REPO / "Helpers/AgentCatalogMCP.swift"
        env = fs.env(root)
        compile_env = fs.compile_env(root, BUILD / "module-cache")
        common = [SOURCES/"Core/TTSRuntime.swift", SOURCES/"App/AgentPeerSigning.swift", SOURCES/"Core/AgentCatalog.swift"]
        server_src = [SOURCES/"App/LocalInstructionSocket.swift", SOURCES/"App/AgentSessionController.swift",
                      SOURCES/"Core/Logging.swift", SOURCES/"Core/AgentTrustStore.swift",
                      SOURCES/"Core/AgentDeliveryProofs.swift", SOURCES/"Core/ExplanationDraftWorkspace.swift", SOURCES/"Core/DraftStore.swift",
                      SOURCES/"Core/AgentInstructionEditing.swift",
                      HERE / "LocalExplanationDraftSocketProbe.swift"]
        other_src = root / "Other.swift"
        other_src.write_text(helper_src.read_text().replace('version":"2.0"', 'version":"2.0-other"'))

        def compile_signed(name, identifier, files, preview_build):
            binary = root / name
            flags = [*fs.FLAGS, *(["-D", "TTS_LOCAL_PREVIEW"] if preview_build else [])]
            if binary.name.endswith("server"):
                flags.append("-lsqlite3")
            subprocess.run(["/usr/bin/swiftc",*flags,"-framework","Security",*map(str,common+files),"-o",str(binary)],
                           check=True, timeout=300, env=compile_env)
            # The peer check pins a certificate leaf, so these need a certificate.
            fs.sign(binary, identifier, certificate=True)

        for name, identifier, files in (("helper",app_id+".agent-helper",[helper_src]),
                                        ("server",app_id,server_src),
                                        ("other",app_id+".agent-helper",[other_src])):
            compile_signed(name, identifier, files, preview)
        if preview:
            compile_signed("product-helper", APP_ID+".agent-helper", [helper_src], False)
            compile_signed("product-server", APP_ID, server_src, False)
            compile_signed("wrong-id", APP_ID+".agent-helper", [helper_src], True)
        shutil.copy2(root / "server", root / "unhardened")
        fs.sign(root / "unhardened", app_id, certificate=True, runtime=False)
        # Known zero-capability value; explicitly does not enable a network client.
        marker = {"com.apple.security.network.client": False}
        entitlements = root / "TestEntitlements.plist"
        entitlements.write_bytes(plistlib.dumps(marker))
        for base, identifier in (("helper", app_id+".agent-helper"), ("server", app_id)):
            entitled = root / ("entitled-" + base)
            shutil.copy2(root / base, entitled)
            fs.sign(entitled, identifier, certificate=True, entitlements=entitlements)
            embedded = subprocess.check_output(["/usr/bin/codesign","--display","--xml","--entitlements","-",str(entitled)],
                                               stderr=subprocess.DEVNULL, timeout=12)
            assert plistlib.loads(embedded) == marker

        # Two sessions of one agent app share its key only when the app is a registered,
        # certificate-signed host (#13); an unverified host gets a key per helper process.
        from run_agent_app_connections import build_hosts
        hosts = build_hosts(root, compile_env)

        def launch(path, *args, host=None):
            return subprocess.Popen([*([str(hosts[host])] if host else []), str(root/path), *args], cwd=root, env=env,
                                    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)

        # Expected hash is absolute; socket address remains relative to this isolated fixture.
        # No PIN environment, PID arguments, or manually prepared sockets are given to clients.
        process = []
        hosted = set()
        def start(name, *args, host=None):
            proc = launch(name, *args, host=host)
            process.append(proc)
            if host:
                hosted.add(proc.pid)
            return proc

        def start_server(name="server", helper="helper", waiting=90000, directory=ipc):
            proc = start(name, directory, str(root / helper), str(waiting))
            assert read(proc) == "ready"
            return proc

        def status(client):
            return rpc(client, "tools/call", {"name":"tts_agent_status"})["structuredContent"]["status"]

        def approved(server, client):
            """Receipt on no longer pairs a new agent app (#13): approve its request,
            as the user would in the Agent tab, and return its status afterwards."""
            state = status(client)
            if state != "approval_required":
                return state
            # A request carries the helper's PID. A helper started through a registered host
            # is that host's child; two sessions of one app may both be asking, so only
            # this client's own request is approved.
            helper = fs.helper_pid(client.pid) if client.pid in hosted else client.pid
            everything = json.loads(command(server, "requests"))
            pending = [r for r in everything if r["pid"] == helper]
            assert len(pending) == 1, (helper, everything)
            assert command(server, "approve " + pending[0]["id"]) == "ok"
            return status(client)

        a, b = start("helper", host="A"), start("helper", host="A")
        other, entitled_helper = start("other"), start("entitled-helper")
        try:
            for h in a,b,other,entitled_helper: initialize(h, server_name)
            assert status(a) == "app_unavailable"
            assert f"Open {display_name}" in message(call(a, "get_tts_instructions", profile=FIXTURE_SELECTOR))
            if preview:
                product = start("product-helper")
                initialize(product)
                product_ipc = "codebasic-tts-mcp-" + str(os.getuid())
                product_server = start_server("product-server", "product-helper", directory=product_ipc)
                assert command(product_server, "pair") == "ok" and command(product_server, "enable") == "ok"
                assert approved(product_server, product) == "receiving_only" and status(a) == "app_unavailable"
                rejected = start_server(helper="wrong-id")
                wrong_id = start("wrong-id")
                initialize(wrong_id, server_name)
                assert command(rejected, "pair") == "ok" and command(rejected, "enable") == "ok"
                assert status(wrong_id) == "app_unavailable"
                assert not json.loads(command(rejected, "snapshot"))["paired"]
                assert command(rejected, "end") == "ok"
                local = start_server()
                assert command(local, "pair") == "ok" and command(local, "enable") == "ok"
                assert approved(local, a) == status(product) == "receiving_only"
                assert call(a,"submit_tts_draft",idempotency_key="cross",display_text="synthetic preview")["structuredContent"]["status"] == "accepted"
                assert json.loads(command(local, "snapshot"))["editor"] == "synthetic preview"
                assert json.loads(command(product_server, "snapshot"))["editor"] == ""
                assert command(local, "end") == command(product_server, "end") == "ok"
                print("coexisting signed product and preview listeners are isolated by socket namespace and helper identifier")
            for rejected in ("unhardened", "entitled-server"):
                server = start_server(rejected)
                assert command(server, "pair") == "no"
                assert status(a) == "app_unavailable"
                stop(server)
            server = start_server(helper="entitled-helper")
            assert command(server, "pair") == "ok"
            assert status(entitled_helper) == "signing_required"
            # A same-UID unsigned connection cannot cause a pairing.
            probe = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            with probe:
                # The fixture lives under the worktree but the wire path must fit in sun_path.
                previous = Path.cwd()
                try:
                    os.chdir(root)
                    probe.connect(ipc + "/p.sock")
                    probe.sendall(b'{"schema_version":2}\n')
                    probe.shutdown(socket.SHUT_WR)
                    try:
                        assert probe.recv(128) == b""
                    except ConnectionResetError:
                        pass
                finally:
                    os.chdir(previous)
            assert not json.loads(command(server,"snapshot"))["paired"]
            assert command(server, "end") == "ok"
            # An approval request expires and never transfers automatically. Since #31 the
            # ready signal makes waiting helpers ask at once, so the request is what is timed.
            server = start_server(waiting=180)
            assert command(server, "pair") == "ok" and command(server, "enable") == "ok"
            assert status(a) == "approval_required" and status(b) == "approval_required"
            assert json.loads(command(server, "requests"))
            # Each helper makes at most one signal-driven attempt per second (+0.25 s
            # jitter) and may follow up once, so a late request can appear about 1.3 s
            # after enable. The list has to stay empty for longer than that: every
            # request, late ones included, expires on its own and none is approved.
            deadline, quiet_since = time.monotonic() + 5, None
            while time.monotonic() < deadline:
                leftover = json.loads(command(server, "requests"))
                if leftover:
                    quiet_since = None
                elif quiet_since is None:
                    quiet_since = time.monotonic()
                elif time.monotonic() - quiet_since > 1.5:
                    break
                time.sleep(0.05)
            assert leftover == [] and quiet_since is not None and time.monotonic() - quiet_since > 1.5, leftover
            assert status(a) == "approval_required" and not json.loads(command(server, "snapshot"))["paired"]
            assert command(server, "end") == "ok"

            server = start_server()
            assert command(server, "pair") == "ok"
            assert command(server, "enable") == "ok"
            assert status(other) == "app_unavailable" # same leaf/ID, wrong helper hash
            assert json.loads(command(server, "snapshot"))["waiting"]
            assert approved(server, a) == "receiving_only" # no profile or instruction read
            assert status(b) == "other_agent"
            unselected = command(server, "save-new-instruction")
            assert unselected != "no" and status(a) == "receiving_only"
            assert call(a,"get_tts_instructions",profile=unselected)["isError"]
            assert call(a,"get_tts_instructions")["isError"]
            draft = dict(idempotency_key="doc-1", display_text="첫 번째 대본")
            assert call(b,"submit_tts_draft",**draft)["isError"]
            assert call(a,"submit_tts_draft",**{**draft,"profile":FIXTURE_SELECTOR})["isError"]
            assert call(a,"submit_tts_draft",**{**draft,"display_text":"x"*8193})["isError"]
            assert call(a,"submit_tts_draft",**draft)["structuredContent"]["status"] == "accepted"
            assert call(a,"submit_tts_draft",**draft)["structuredContent"]["status"] == "duplicate"
            assert call(a,"submit_tts_draft",**{**draft,"display_text":"바뀐 대본"})["isError"]
            info = json.loads(command(server, "snapshot"))
            assert info["editor"] == info["original"] == "첫 번째 대본"
            assert not info["canRevert"] and info["associated"] == ""
            assert command(server, "edit-document") == "ok"
            assert command(server, "begin-clear") == "ok"
            first_id = json.loads(command(server, "snapshot"))["editorID"]
            second = dict(idempotency_key="doc-2", display_text="두 번째 대본 e\u0301\n",
                          speech_text="  음성 원문 e\u0301\n")
            assert call(a,"submit_tts_draft",**second)["structuredContent"]["status"] == "accepted"
            assert command(server, "edit-document") == "ok"
            assert command(server, "edit-speech") == "ok"
            third = dict(idempotency_key="doc-3", display_text="세 번째 대본")
            assert call(a,"submit_tts_draft",**third)["structuredContent"]["status"] == "accepted"
            assert command(server, "confirm-clear") == "ok"
            info = json.loads(command(server, "snapshot"))
            assert info["editor"] == "세 번째 대본" and info["editorID"] != first_id
            assert info["tabs"] == ["첫 번째 대본", "두 번째 대본 e\u0301", "세 번째 대본"]
            assert info["dirty"] == [True, True, False]
            assert command(server, "switch-tab 1") == "ok"
            info = json.loads(command(server, "snapshot"))
            assert info["editor"] == "직접 수정: " + second["display_text"] and info["canRevert"]
            assert info["speech"] == "음성 수정: " + second["speech_text"]
            assert command(server, "revert-document") == "ok"
            info = json.loads(command(server, "snapshot"))
            assert info["editor"].encode() == second["display_text"].encode()
            assert info["speech"].encode() == second["speech_text"].encode()
            assert command(server, "switch-tab 0") == "ok"
            info = json.loads(command(server, "snapshot"))
            assert info["editor"] == "직접 수정: 첫 번째 대본" and info["editorID"] == first_id
            assert command(server, "begin-clear") == "ok" and command(server, "confirm-clear") == "ok"
            assert json.loads(command(server, "snapshot"))["editor"] == ""
            assert command(server, "revert-document") == "ok"
            assert json.loads(command(server, "snapshot"))["editor"] == draft["display_text"]
            print("fixed clear: two arrivals leave the current document and parked edits intact; target clear and exact two-field revert passed")

            # Optional instruction is separate, pins only the selected saved revision, and cannot be bypassed.
            assert command(server, "select") == "ok" and status(a) == "ready"
            plain = dict(idempotency_key="will-not-bypass", display_text="범위 확인")
            assert call(a,"submit_tts_draft",**plain)["structuredContent"]["status"] == "instruction_required"
            assert call(a,"get_tts_instructions",profile="explain")["isError"]
            prior = call(a,"get_tts_instructions")["structuredContent"]
            assert prior["instructions"].encode() == "합성 지시 e\u0301\n".encode() and "proof" not in prior
            separately_saved = command(server, "save-new-instruction")
            assert separately_saved not in ("no", unselected) and status(a) == "ready"
            assert call(a,"get_tts_instructions",profile=separately_saved)["isError"]
            assert call(a,"get_tts_instructions")["structuredContent"] == prior
            print("saving a new instruction leaves receiving-only or the previously shared instruction active")
            fields = dict(profile=FIXTURE_SELECTOR, revision=prior["revision"], idempotency_key="linked", display_text="연결된 대본")
            assert call(a,"submit_explanation_draft",**fields)["structuredContent"]["status"] == "accepted"
            assert json.loads(command(server, "snapshot"))["associated"] == FIXTURE_SELECTOR
            assert call(a,"submit_explanation_draft",**fields)["structuredContent"]["status"] == "duplicate"
            assert call(a,"submit_explanation_draft",**{**fields,"idempotency_key":"linked-repeat"})["structuredContent"]["status"] == "accepted"
            assert command(server, "select-alternate") == "ok"
            assert call(a,"submit_explanation_draft",**fields)["structuredContent"]["status"] == "unproven"
            assert command(server, "select") == "ok"
            assert call(a,"submit_explanation_draft",**fields)["structuredContent"]["status"] == "unproven"
            assert call(a,"get_tts_instructions")["structuredContent"] == prior
            assert command(server,"edit-buffer") == "ok"
            assert call(a,"get_tts_instructions")["structuredContent"] == prior
            assert command(server,"save-buffer") == "ok"
            assert status(a) == "instruction_required"
            assert call(a,"submit_tts_draft",**plain)["structuredContent"]["status"] == "instruction_required"
            assert call(a,"submit_explanation_draft",**fields)["isError"]
            assert command(server,"select") == "ok"
            revised = call(a,"get_tts_instructions")["structuredContent"]
            assert revised["revision"] != prior["revision"] and revised["instructions"] == "저장하지 않은 합성 지시"
            assert command(server,"invalidate-pending") == "ok"  # The selected scope survives an edit.
            assert status(a) == "instruction_required"
            assert command(server,"delete") == "ok"
            assert status(a) == "receiving_only"
            assert json.loads(command(server, "snapshot"))["scope"] == ""
            stale = {**fields, "revision":revised["revision"], "idempotency_key":"stale-deleted"}
            snapshot = json.loads(command(server, "snapshot"))
            assert call(a,"submit_explanation_draft",**stale)["structuredContent"]["status"] == "unproven"
            assert json.loads(command(server, "snapshot")) == snapshot
            assert call(a,"submit_tts_draft",**plain)["structuredContent"]["status"] == "accepted"
            print("fixed deletion: edited selection clears on deletion, generic draft opens and stale linked draft is refused")

            assert command(server, "disable") == "ok"
            # Receipt off keeps the approval; the app reports "disabled" (#31 receipt choice).
            assert status(a) == "disabled" and call(a,"submit_tts_draft",**plain)["isError"]
            assert command(server, "enable") == "ok"
            assert call(a,"submit_tts_draft",**plain)["structuredContent"]["status"] == "duplicate"
            assert command(server, "close-tab 0") == "ok"
            alias = {**plain, "idempotency_key":"intentional-repeat"}
            assert call(a,"submit_tts_draft",**alias)["structuredContent"]["status"] == "accepted"
            assert call(a,"submit_tts_draft",**alias)["structuredContent"]["status"] == "duplicate"
            assert "Retry key already used" in message(call(a,"submit_tts_draft",**{**alias,"display_text":"changed"}))
            print("fixed key policy: distinct key opens intentional repeat, and reused key with changed text conflicts")

            server.kill()
            server.wait(timeout=3)
            assert status(a) == "app_unavailable"
            server = start_server()
            assert command(server, "pair") == "ok"
            assert status(a) == "approval_required"
            assert not json.loads(command(server, "snapshot"))["paired"]
            assert call(a,"submit_tts_draft",**draft)["isError"]
            assert command(server,"enable") == "ok" and approved(server, a) == "receiving_only"
            assert call(a,"submit_explanation_draft",**fields)["isError"] # old proof cannot authorize a new instance
            for index in range(6):
                args = {"idempotency_key":f"cap-{index}","display_text":f"합성 문서 {index}"}
                assert call(a,"submit_tts_draft",**args)["structuredContent"]["status"] == "accepted"
                assert command(server,"edit-document") == "ok"
                assert command(server,"edit-speech") == "ok"
            # No document limit: a seventh arrives beside six edited ones and touches none of them.
            assert command(server, "disable") == "ok" and command(server, "enable") == "ok"
            seventh = call(a,"submit_tts_draft",idempotency_key="cap-overflow",display_text="일곱 번째 문서")
            assert seventh["structuredContent"]["status"] == "accepted"
            snapshot = json.loads(command(server,"snapshot"))
            assert len(snapshot["tabs"]) == 7 and all(snapshot["dirty"][:6]) and not snapshot["dirty"][6]
            assert command(server, "switch-tab 5") == "ok" and command(server, "close-tab 6") == "ok"
            snapshot = json.loads(command(server,"snapshot"))
            assert len(snapshot["tabs"]) == 6 and all(snapshot["dirty"])
            assert snapshot["editor"] == "직접 수정: 합성 문서 5"
            for index in range(6):
                assert command(server, f"switch-tab {index}") == "ok"
                snapshot = json.loads(command(server, "snapshot"))
                assert snapshot["editor"] == f"직접 수정: 합성 문서 {index}" and snapshot["speech"] == "음성 수정: "
            # Per-app off (#13): `disconnect <id>` stops the app's receipt and keeps its approval;
            # every session of that app is told "disabled".
            [record] = json.loads(command(server, "clients"))
            assert command(server, "disconnect " + record["id"]) == "ok"
            states = status(a), status(b)
            assert states == ("disabled", "disabled"), states
            assert call(a,"submit_tts_draft",**{**draft,"idempotency_key":"while-off"})["isError"]
            assert call(b,"submit_tts_draft",**draft)["isError"]
            assert not json.loads(command(server,"snapshot"))["receiving"]
            assert command(server, "resume " + record["id"]) == "ok"
            states = status(a), status(b)
            assert states == ("receiving_only", "other_agent"), states
            assert json.loads(command(server, "requests")) == []
            # Takeover: when the connected session ends, the app's other session connects
            # with no new approval and receives.
            stop(a)
            assert status(b) == "receiving_only" and json.loads(command(server, "requests")) == []
            takeover = call(b,"submit_tts_draft",idempotency_key="takeover",display_text="이어받은 세션 대본")
            assert takeover["structuredContent"]["status"] == "accepted"
            assert json.loads(command(server,"snapshot"))["receiving"]
            a, b = b, None  # the remaining session carries on below
            print("per-app off: both sessions refused and the approval kept; resume restores; the second session takes over when the first ends, without a new approval")
            assert command(server, "end") == "ok"

            # Deleting an unrelated profile cannot change an absent or different scope.
            for select_other in (False, True):
                server = start_server()
                assert command(server, "pair") == "ok" and command(server, "enable") == "ok"
                assert approved(server, a) == "receiving_only"
                if select_other:
                    assert command(server, "select-alternate") == "ok"
                    assert call(a,"get_tts_instructions")["structuredContent"]["profile"] == "continue"
                before = json.loads(command(server, "snapshot"))
                assert command(server, "delete") == "ok"
                assert json.loads(command(server, "snapshot")) == before
                assert status(a) == ("ready" if select_other else "receiving_only")
                assert command(server, "end") == "ok"

            server = start_server()
            assert command(server, "pair") == "ok" and command(server, "enable") == "ok"
            assert approved(server, a) == "receiving_only" and command(server, "select") == "ok"
            assert command(server, "delete") == "ok" and status(a) == "receiving_only"
            assert command(server, "end") == "ok"

            server = start_server()
            assert command(server, "pair") == "ok" and command(server, "select") == "ok"
            assert command(server, "delete") == "ok"
            assert command(server, "enable") == "ok" and approved(server, a) == "receiving_only"
            assert command(server, "end") == "ok"

            server = start_server()
            assert command(server, "pair") == "ok" and command(server, "enable") == "ok"
            assert approved(server, a) == "receiving_only"
            for index in range(128):
                if index and index % 6 == 0:
                    assert command(server, "disable") == "ok" and command(server, "enable") == "ok"
                if index == 6:
                    before = json.loads(command(server, "snapshot"))
                    assert before["tabs"] == [f"document {number}" for number in range(6)]
                    assert before["editor"] == "document 5" and not any(before["dirty"])
                    assert command(server, "switch-tab 0") == "ok"
                    assert json.loads(command(server, "snapshot"))["editor"] == "document 0"
                    assert command(server, "switch-tab 5") == "ok"
                    print("unedited burst: six receipts remain listed and the first can still be opened")
                if index >= 6:
                    assert command(server, "close-tab 0") == "ok"
                assert call(a,"submit_tts_draft",idempotency_key=f"key-{index}",
                            display_text=f"document {index}")["structuredContent"]["status"] == "accepted"
                if index == 6:
                    assert json.loads(command(server, "snapshot"))["editor"] == "document 6"
                    print("unedited burst: a seventh receipt is accepted and opens as the latest draft")
            assert command(server, "close-tab 0") == "ok"
            assert command(server, "disable") == "ok" and command(server, "enable") == "ok"
            assert call(a,"submit_tts_draft",idempotency_key="overflow",
                        display_text="overflow")["structuredContent"]["status"] == "accepted"
            assert call(a,"submit_tts_draft",idempotency_key="key-1",
                        display_text="document 1")["structuredContent"]["status"] == "duplicate"
            assert "Retry key already used" in message(call(a,"submit_tts_draft",idempotency_key="key-1",
                                                           display_text="different"))
            assert command(server, "end") == "ok"
            print("bounded key ledger: a long connection keeps accepting new keys and remembers the most recent 128")
            print("signed stdio MCP: no-profile first receipt, wrong helper and restart disabled, bounded inputs, idempotency, linked/stale scope, dirty tabs, exact revert and no playback")
        finally:
            for proc in process: stop(proc)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--preview", action="store_true", help="validate the preview namespace and core draft contract")
    main(parser.parse_args().preview)
