"""Allow a paired CapraLink peer to use a Mac microphone for a bounded time."""

import argparse
from contextlib import ExitStack
import ctypes
import fcntl
import hashlib
import hmac
import json
import os
from pathlib import Path
import secrets
import select
import signal
import socket
import subprocess
import sys
import tempfile
import time


SUPPORT = Path.home() / "Library/Application Support"
BRIDGE = SUPPORT / "RustDeskVoiceBridge"
CAPRALINK = SUPPORT / "CapraLink"
TIMEOUT_SECONDS = 1.5
POLL_SECONDS = 0.1


def request(command, args=None):
    token = (CAPRALINK / "rpc.token").read_text().strip().encode()
    nonce = secrets.token_hex(32)

    def proof(role, first, second):
        return hmac.new(token, (role + first + second).encode(), hashlib.sha256).hexdigest()

    with socket.create_connection(("127.0.0.1", 47801), timeout=2) as link:
        with link.makefile("rwb") as stream:
            def send(data):
                stream.write(json.dumps(data).encode() + b"\n")
                stream.flush()

            send({"nonce": nonce})
            reply = json.loads(stream.readline(65536))
            theirs = reply["nonce"]
            if not hmac.compare_digest(reply["proof"], proof("daemon", nonce, theirs)):
                raise RuntimeError("CapraLink authentication failed")
            send({"proof": proof("client", theirs, nonce), "cmd": command, "args": args})
            answer = json.loads(stream.readline(1048576))
            if "err" in answer:
                raise RuntimeError(answer["err"])
            return answer["ok"]


class AudioProperty(ctypes.Structure):
    _fields_ = [("selector", ctypes.c_uint32), ("scope", ctypes.c_uint32), ("element", ctypes.c_uint32)]


def read_property(core_audio, object_id, name):
    address = AudioProperty(int.from_bytes(name.encode(), "big"), int.from_bytes(b"glob", "big"), 0)
    size = ctypes.c_uint32()
    if core_audio.AudioObjectGetPropertyDataSize(object_id, ctypes.byref(address), 0, None, ctypes.byref(size)):
        raise RuntimeError("Core Audio property size query failed")
    data = (ctypes.c_uint32 * (size.value // 4))()
    if core_audio.AudioObjectGetPropertyData(object_id, ctypes.byref(address), 0, None, ctypes.byref(size), ctypes.byref(data)):
        raise RuntimeError("Core Audio property query failed")
    return list(data)[:size.value // 4]


def local_input_active(core_audio, capralink):
    for audio_process in read_property(core_audio, 1, "prs#"):
        try:
            if not any(read_property(core_audio, audio_process, "piri")):
                continue
            process, = read_property(core_audio, audio_process, "ppid")
        except RuntimeError:
            # A process can leave the list between queries.
            if audio_process not in read_property(core_audio, 1, "prs#"):
                continue
            raise
        result = subprocess.run(
            ["/bin/ps", "-p", str(process), "-o", "comm="],
            stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=1,
        )
        path = result.stdout.strip()
        if path and Path(path).resolve() != capralink:
            return True
    return False


def set_input(device):
    request("patch_settings", {
        "patch": {"input": device, "output": "none", "auto_reconnect": False, "mute": False, "ptt": "off"}
    })


def check_pair():
    state = request("state")
    if len([device for device in state["devices"] if device["paired"]]) != 1:
        raise RuntimeError("Keep Mac CapraLink paired only with the Windows bridge computer")
    if state["stats"] is not None:
        raise RuntimeError("Disconnect the current CapraLink audio session first")


def microphone_id(name):
    devices = [item for item in request("devices")["inputs"] if item["name"] == name]
    if len(devices) != 1:
        raise RuntimeError("Select one available microphone by its exact name")
    return devices[0]["id"]


def atomic_write(destination, content):
    with tempfile.NamedTemporaryFile(dir=BRIDGE, delete=False) as output:
        temporary = Path(output.name)
        try:
            output.write(content)
            output.close()
            temporary.replace(destination)
        finally:
            temporary.unlink(missing_ok=True)


def install(app, microphone):
    executable = (Path(app).expanduser() / "Contents/MacOS/capralink").resolve(strict=True)
    microphone_id(microphone)
    check_pair()
    BRIDGE.mkdir(mode=0o700, exist_ok=True)
    if BRIDGE.is_symlink() or BRIDGE.stat().st_uid != os.getuid() or BRIDGE.stat().st_mode & 0o077:
        raise RuntimeError("The microphone bridge directory must be private and owned by this user")
    with (BRIDGE / "capture.lock").open("a") as guard:
        fcntl.flock(guard, fcntl.LOCK_EX | fcntl.LOCK_NB)
        set_input("none")
        atomic_write(BRIDGE / "microphone-lease.py", Path(__file__).read_bytes())
        settings = {"capralink": str(executable), "microphone": microphone}
        atomic_write(BRIDGE / "config.json", json.dumps(settings).encode())
    print("Microphone bridge installed and idle.")


def lease(is_local_active, microphone, heartbeat):
    if is_local_active():
        print("busy", flush=True)
        return
    check_pair()
    device = microphone_id(microphone)
    try:
        set_input(device)
        print("ready", flush=True)
        deadline = time.monotonic() + TIMEOUT_SECONDS
        while time.monotonic() < deadline:
            readable, _, _ = select.select([heartbeat], [], [], POLL_SECONDS)
            if readable:
                if not os.read(heartbeat, 1024):
                    break
                deadline = time.monotonic() + TIMEOUT_SECONDS
            if is_local_active():
                print("busy", flush=True)
                break
    finally:
        try:
            request("disconnect")
        finally:
            set_input("none")


def standby(is_local_active, resolve_device, guard_path):
    """Serve press numbers over SSH. Zero releases; repeats renew only that press."""
    fd = sys.stdin.fileno()
    pending = b""
    selected = newest = wanted = 0
    deadline = 0.0
    poll, timeout = 0.075, 1.5
    print("standby", flush=True)

    with ExitStack() as resources:
        while True:
            readable, _, _ = select.select([fd], [], [], poll if selected else None)
            if readable:
                chunk = os.read(fd, 4096)
                if not chunk:
                    return
                pending += chunk
                lines = pending.split(b"\n")
                pending = lines.pop()
                if len(pending) > 20:
                    raise ValueError("Invalid control frame")
                for line in lines:
                    if not line.isdigit() or len(line) > 18:
                        raise ValueError("Invalid press number")
                    incoming = int(line)
                    if incoming != wanted:
                        newest = max(newest, wanted)
                    wanted = incoming
                    deadline = time.monotonic() + timeout

            if selected:
                reason = None
                if wanted != selected:
                    reason = "idle"
                elif time.monotonic() >= deadline:
                    reason = "expired"
                elif is_local_active():
                    reason = "busy"
                if reason:
                    resources.close()
                    print(reason, selected, flush=True)
                    selected = 0

            if wanted <= newest:
                continue
            newest = wanted
            try:
                guard = resources.enter_context(guard_path.open("a"))
                fcntl.flock(guard, fcntl.LOCK_EX | fcntl.LOCK_NB)
                if is_local_active():
                    resources.close()
                    print("busy", wanted, flush=True)
                    continue
                device = resolve_device()
                # LIFO cleanup disconnects audio before resetting the microphone.
                resources.callback(set_input, "none")
                resources.callback(request, "disconnect")
                set_input(device)
            except BlockingIOError:
                resources.close()
                print("busy", wanted, flush=True)
                continue
            except (OSError, RuntimeError, ValueError):
                resources.close()
                print("failed", wanted, flush=True)
                continue
            selected = wanted
            print("ready", selected, flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--install", nargs=2, metavar=("APP", "MICROPHONE"))
    modes.add_argument("--list-inputs", action="store_true")
    modes.add_argument("--check", action="store_true")
    modes.add_argument("--standby", action="store_true")
    args = parser.parse_args()
    if args.install:
        install(*args.install)
        return
    if args.list_inputs:
        for device in request("devices")["inputs"]:
            print(device["name"])
        return

    settings = json.loads((BRIDGE / "config.json").read_text())
    capralink = Path(settings["capralink"]).resolve(strict=True)
    core_audio = ctypes.CDLL("/System/Library/Frameworks/CoreAudio.framework/CoreAudio")

    def is_local_active():
        return local_input_active(core_audio, capralink)

    if args.check:
        microphone_id(settings["microphone"])
        check_pair()
        print(json.dumps({"local_input_active": is_local_active()}))
        return

    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))
    signal.signal(signal.SIGHUP, lambda *_: sys.exit(1))
    if args.standby:
        def resolve_device():
            check_pair()
            return microphone_id(settings["microphone"])

        standby(is_local_active, resolve_device, BRIDGE / "capture.lock")
        return
    with (BRIDGE / "capture.lock").open("a") as guard:
        fcntl.flock(guard, fcntl.LOCK_EX | fcntl.LOCK_NB)
        lease(is_local_active, settings["microphone"], sys.stdin.fileno())


if __name__ == "__main__":
    main()
