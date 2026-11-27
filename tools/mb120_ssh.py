"""Connect to the temporary key-only Dropbear service on the MB120.

Dropbear 2012.55 only offers SHA-1-era SSH algorithms. Modern SSH clients
disable those algorithms, so this helper enables them for this single pinned
LAN endpoint instead of weakening the machine-wide SSH configuration.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import shlex
import socket
import sys
from hashlib import sha1
from pathlib import Path

import paramiko
import tv_config
from mb120_discovery import find_tv_host
from cryptography.hazmat.primitives import hashes
from paramiko.kex_group14 import KexGroup14SHA256


class KexGroup14SHA1(KexGroup14SHA256):
    name = "diffie-hellman-group14-sha1"
    hash_algo = sha1


def enable_mb120_legacy_algorithms() -> None:
    paramiko.Transport._kex_info[KexGroup14SHA1.name] = KexGroup14SHA1
    paramiko.Transport._key_info["ssh-rsa"] = paramiko.RSAKey
    paramiko.Transport._preferred_keys = ("ssh-rsa",)
    paramiko.Transport._preferred_pubkeys = ("ssh-rsa",)
    paramiko.RSAKey.HASHES["ssh-rsa"] = hashes.SHA1


def fingerprint_sha256(key: paramiko.PKey) -> str:
    digest = hashlib.sha256(key.asbytes()).digest()
    return "SHA256:" + base64.b64encode(digest).decode("ascii").rstrip("=")


def connect_socket(args: argparse.Namespace) -> socket.socket:
    source = getattr(args, "source_address", None)
    return socket.create_connection(
        (args.host, args.port), timeout=6,
        source_address=(source, 0) if source else None,
    )


def open_transport(args: argparse.Namespace) -> paramiko.Transport:
    enable_mb120_legacy_algorithms()
    client_key = paramiko.RSAKey.from_private_key_file(str(args.key))
    sock = connect_socket(args)
    transport = paramiko.Transport(sock)
    security = transport.get_security_options()
    security.kex = [KexGroup14SHA1.name]
    security.key_types = ["ssh-rsa"]
    security.digests = ["hmac-sha1"]
    transport.start_client(timeout=6)

    actual = fingerprint_sha256(transport.get_remote_server_key())
    if not args.host_key:
        transport.close()
        raise RuntimeError(
            "No pinned SSH host key. The TV offered " + actual + ". If you set up this TV's "
            "Dropbear key yourself, add it as ssh_host_key in tv.config.json."
        )
    if actual != args.host_key:
        transport.close()
        raise RuntimeError(
            "TV SSH host key mismatch: expected "
            + args.host_key
            + ", received "
            + actual
        )

    transport.auth_publickey(args.user, client_key)
    if not transport.is_authenticated():
        transport.close()
        raise RuntimeError("Public-key authentication was rejected")
    return transport


def default_tv_host() -> str:
    return find_tv_host()



def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("command", nargs="*", default=None)
    parser.add_argument("-c", "--cmd", help="Command string to run")
    parser.add_argument("--stdin", action="store_true", help="Read command from standard input")
    parser.add_argument("--host", help="TV address; otherwise discover it by its MAC")
    parser.add_argument("--port", type=int, default=2222)
    parser.add_argument("--source-address", help="Bind to a PC IPv4 address, e.g. its direct TV Ethernet port")
    parser.add_argument("--user", default="root")
    parser.add_argument(
        "--upload",
        nargs=2,
        metavar=("LOCAL_FILE", "REMOTE_FILE"),
        help="Copy one file to the TV without requiring an SFTP server",
    )
    parser.add_argument(
        "--download",
        nargs=2,
        metavar=("REMOTE_FILE", "LOCAL_FILE"),
        help="Read one TV file into a local file without requiring SFTP",
    )
    parser.add_argument(
        "--key",
        type=Path,
        default=Path(__file__).resolve().parents[1] / ".secrets" / "mb120_codex",
    )
    parser.add_argument(
        "--host-key",
        default=tv_config.get("ssh_host_key"),
    )
    args = parser.parse_args()
    if not args.host:
        try:
            args.host = default_tv_host()
        except (RuntimeError, OSError) as error:
            parser.exit(1, str(error) + "\n")

    if args.stdin:
        cmd_to_run = sys.stdin.read().strip()
    elif args.cmd:
        cmd_to_run = args.cmd
    elif args.command:
        cmd_to_run = " ".join(args.command)
    else:
        cmd_to_run = "id; uname -a; pwd"

    transport = None
    channel = None
    try:
        transport = open_transport(args)
        channel = transport.open_session(timeout=6)
        if args.upload:
            local_path = Path(args.upload[0])
            remote_path = args.upload[1]
            payload = local_path.read_bytes()
            channel.exec_command("cat > " + shlex.quote(remote_path))
            channel.sendall(payload)
            channel.shutdown_write()
        elif args.download:
            remote_path = args.download[0]
            local_path = Path(args.download[1])
            channel.exec_command("cat " + shlex.quote(remote_path))
        elif args.stdin or "\n" in cmd_to_run:
            channel.exec_command("sh")
            channel.sendall(cmd_to_run.encode("utf-8") + b"\n")
            channel.shutdown_write()
        else:
            channel.exec_command(cmd_to_run)
        stdout = channel.makefile("r", -1).read()
        stderr = channel.makefile_stderr("r", -1).read()
        if args.download:
            status = channel.recv_exit_status()
            if status == 0:
                local_path.parent.mkdir(parents=True, exist_ok=True)
                local_path.write_bytes(stdout)
                print(f"Downloaded {len(stdout)} bytes to {local_path}")
            if stderr:
                sys.stderr.buffer.write(stderr.decode("utf-8", errors="replace").encode("utf-8"))
            return status
        if stdout:
            sys.stdout.buffer.write(stdout.decode("utf-8", errors="replace").encode("utf-8"))
        if stderr:
            sys.stderr.buffer.write(stderr.decode("utf-8", errors="replace").encode("utf-8"))
        status = channel.recv_exit_status()
        if status == 0 and args.upload:
            print(f"Uploaded {len(payload)} bytes to {remote_path}")
        return status
    finally:
        if channel is not None:
            channel.close()
        if transport is not None:
            transport.close()


if __name__ == "__main__":
    raise SystemExit(main())
