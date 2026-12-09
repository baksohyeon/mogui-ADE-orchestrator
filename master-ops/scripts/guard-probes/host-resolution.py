#!/usr/bin/env python3
"""Exercise the guard's remote-host decisions without network dependencies."""

import ast
import collections
import errno
import functools
import ipaddress
import os
from pathlib import Path
import re
import shlex
import signal
import socket
import subprocess
import sys
import threading
import time
from unittest.mock import patch


def main():
    parser = Path(sys.argv[1])
    tree = ast.parse(parser.read_text(encoding="utf-8"), filename=str(parser))
    # Load the remote grammar definitions without running the stdin parser.
    start = next(i for i, node in enumerate(tree.body)
                 if isinstance(node, ast.ClassDef) and node.name == "RemoteShellMismatch")
    end = next(i for i, node in enumerate(tree.body[start:], start)
               if isinstance(node, ast.Assign) and any(
                   isinstance(target, ast.Tuple) for target in node.targets))
    namespace = dict(globals(), SUBSTITUTION_MARKER="SUBSTITUTION",
                     CD_FD_SENTINEL_OPEN="FDOPEN", CD_FD_SENTINEL_CLOSE="FDCLOSE",
                     DEFAULT_HOSTS_FILE="/etc/hosts")
    exec(compile(ast.Module(body=tree.body[start:end], type_ignores=[]), str(parser), "exec"), namespace)
    failures = []

    def row(label, command, addresses=("203.0.113.10",), bind_error=errno.EADDRNOTAVAIL,
            config=None, timeout=False, allowed=False, socket_error=None):
        def resolve(*args, **kwargs):
            return [(socket.AF_INET6 if ":" in address else socket.AF_INET,
                     socket.SOCK_DGRAM, 0, "", (address, 0)) for address in addresses]

        def settings(argv, **kwargs):
            hostname = "guard-remote.example"
            if config and config(argv):
                hostname = "127.0.0.1"
            return subprocess.CompletedProcess(argv, 0, ("hostname " + hostname + "\n").encode())

        def bind(*args):
            if bind_error is not None:
                raise OSError(bind_error, "fixture bind failure")

        namespace["ssh_settings"].cache_clear()
        if "run_ssh_config_query" in namespace:
            namespace["run_ssh_config_query"] = lambda argv, timeout: settings(argv).stdout.decode()
            namespace["LOOKUP_DEADLINE"].clear()
        with patch.object(socket, "getaddrinfo", side_effect=resolve), \
             patch.object(socket, "socket") as probe, \
             patch.object(subprocess, "run", side_effect=settings), \
             patch.dict(os.environ, {}, clear=True):
            probe.return_value.__enter__.return_value.bind.side_effect = bind
            if socket_error is not None:
                probe.side_effect = OSError(socket_error, "fixture socket failure")
            error = None
            try:
                if timeout:
                    with patch.object(threading, "Thread"):
                        result = namespace["remote_shell_writes"](shlex.split(command), command.split()[0])
                else:
                    result = namespace["remote_shell_writes"](shlex.split(command), command.split()[0])
            except OSError as exc:
                error = exc
                result = None
        if error or (result is not None) != allowed:
            failures.append(label)
            print("FAIL: host resolution: " + label)
        else:
            print("PASS: host resolution: " + label)

    for label, address in (
        ("IPv4 unspecified", "0.0.0.0"),
        ("IPv4 zero network", "0.1.2.3"),
        ("IPv4 link local", "169.254.1.2"),
        ("IPv4 multicast", "224.0.0.1"),
        ("IPv6 unspecified", "::"),
        ("IPv6 link local", "fe80::1234"),
        ("IPv6 multicast", "ff02::1"),
        ("IPv4 mapped loopback", "::ffff:127.0.0.1"),
        ("IPv4 mapped link local", "::ffff:169.254.1.2"),
        ("IPv4 compatible address", "::192.0.2.1"),
        ("NAT64 address", "64:ff9b::c000:201"),
        ("malformed resolver address", "invalid"),
    ):
        row(label, "ssh guard-target touch /outside/x", addresses=(address,))
    row("mixed remote and link-local answers", "scp ./a guard-target:/outside/x",
        addresses=("203.0.113.10", "169.254.1.2"))
    row("empty DNS answer", "ssh guard-target touch /outside/x", addresses=())
    row("DNS timeout", "rsync -e ssh ./a guard-target:/outside/x", timeout=True)
    row("bind permission failure", "ssh guard-target touch /outside/x", bind_error=errno.EACCES)
    row("socket creation failure", "ssh guard-target touch /outside/x", socket_error=errno.EMFILE)
    row("ssh Match command", "ssh guard-target touch /outside/x", config=lambda argv: "touch" in argv)
    row("scp Match sftp session", "scp ./a guard-target:/outside/x", config=lambda argv: "-s" in argv)
    row("scp Match legacy upload command", "scp -O ./a guard-target:/outside/x",
        config=lambda argv: "scp" in argv and "-t" in argv)
    row("scp Match legacy download command", "scp -O guard-target:/srv/a ./a",
        config=lambda argv: "scp" in argv and "-f" in argv)
    row("rsync Match server command", "rsync -e ssh ./a guard-target:/outside/x",
        config=lambda argv: "--server" in argv)
    row("scp remote-to-remote origin config", "scp -R guard-target:/srv/a guard-other:/srv/a")
    row("remote address control", "ssh guard-target touch /outside/x", allowed=True)
    row("own interface control", "ssh guard-target touch /outside/x", bind_error=None)
    print(f"host-resolution rows: {25 - len(failures)} passed, {len(failures)} failed")
    return bool(failures)


if __name__ == "__main__":
    raise SystemExit(main())
