#!/usr/bin/env python3
"""Exercise application-fed, fixed-length HTTP replies on the NIL interpreter."""

import argparse
import contextlib
import http.client
import os
from pathlib import Path
import socket
import struct
import subprocess
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
WIDTH = 41943043
CHUNK = bytes([0, 255]) + b"NIL-42"


def start(port):
    return http.client.HTTPConnection("127.0.0.1", port, timeout=6)


def get(port, path, method="GET"):
    with contextlib.closing(start(port)) as client:
        client.request(method, path)
        response = client.getresponse()
        return response.status, response.read()


def wait_for_readiness(port, fixture):
    deadline = time.monotonic() + 6
    while time.monotonic() < deadline:
        assert fixture.poll() is None, fixture.returncode
        try:
            assert get(port, "/health") == (200, b"small reply")
            return
        except OSError:
            time.sleep(0.04)
    raise AssertionError("Loopback stream fixture did not start.")


def exact_body(response):
    intact = CHUNK * (65536 // len(CHUNK))
    remaining = WIDTH
    while remaining:
        expected = min(len(intact), remaining)
        assert response.read(expected) == intact[:expected]
        remaining -= expected


def consume_wire_head(reader):
    line = reader.readline()
    assert line == b"HTTP/1.1 206 Partial Content\r\n", line
    fields = {}
    for line in reader:
        if line == b"\r\n":
            break
        name, value = line.rstrip(b"\r\n").split(b": ", 1)
        fields[name.lower()] = value
    return fields


def verify(port):
    with contextlib.closing(start(port)) as client:
        client.request("HEAD", "/stream")
        head = client.getresponse()
        assert head.status == 206 and head.getheader("Content-Length") == str(WIDTH)
        assert head.getheader("Transfer-Encoding") is None
        assert head.read() == b""
        client.request("GET", "/empty")
        empty = client.getresponse()
        assert empty.status == 206 and empty.getheader("Content-Length") == "0"
        assert empty.read() == b""
        client.request("GET", "/small")
        assert client.getresponse().read() == b"small reply"

    with socket.create_connection(("127.0.0.1", port), timeout=6) as client:
        client.sendall(
            b"GET /stream HTTP/1.1\r\nHost: localhost\r\n\r\n"
            b"GET /stream HTTP/1.1\r\nHost: localhost\r\n\r\n"
            b"GET /small HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
        )
        with client.makefile("rb") as source:
            for _ in range(2):
                fields = consume_wire_head(source)
                assert fields[b"content-length"] == str(WIDTH).encode()
                assert b"transfer-encoding" not in fields
                exact_body(source)
            assert source.readline() == b"HTTP/1.1 200 OK\r\n"
            assert source.read().endswith(b"\r\n\r\nsmall reply")

    status, stale_receipts = get(port, "/stale")
    assert status == 200 and int(stale_receipts) >= 1

    with contextlib.closing(start(port)) as client:
        client.request("GET", "/short")
        response = client.getresponse()
        assert response.status == 200 and response.getheader("Content-Length") == str(WIDTH)
        try:
            response.read()
        except http.client.IncompleteRead as error:
            assert error.partial == CHUNK * (65536 // len(CHUNK)) and error.expected == WIDTH - 65536
        else:
            raise AssertionError("The truncated stream appeared complete.")

    with socket.socket() as slow:
        slow.settimeout(6)
        slow.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 8192)
        slow.connect(("127.0.0.1", port))
        slow.sendall(b"GET /stream HTTP/1.1\r\nHost: localhost\r\n\r\n")
        with slow.makefile("rb") as source:
            assert consume_wire_head(source)[b"content-length"] == str(WIDTH).encode()
            assert get(port, "/health") == (200, b"small reply")
        linger = struct.pack("HH" if os.name == "nt" else "ii", 1, 0)
        slow.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, linger)

    deadline = time.monotonic() + 3
    while time.monotonic() < deadline:
        status, count = get(port, "/retired")
        if status == 200 and int(count) == 2:
            break
        time.sleep(0.03)
    else:
        raise AssertionError("The aborted and disconnected producers were not released.")


def run(compiler, interpreter, stdlib, binary, directory):
    artifact = directory / ("binary.nil" if binary else "textual.nil")
    flags = ["--emit-binary-nil"] if binary else []
    subprocess.run([
        compiler, *flags, "--no-bundle", "-I", stdlib, "-I", ROOT / "src",
        "--output", artifact, ROOT / "tests/stream-reply-server.matrix",
    ], check=True, stdout=subprocess.DEVNULL)
    with socket.socket() as reservation:
        reservation.bind(("127.0.0.1", 0))
        port = reservation.getsockname()[1]
    environment = os.environ | {"NILWEB_STREAM_PORT": str(port)}
    with tempfile.TemporaryFile() as output, subprocess.Popen(
        [interpreter, artifact], env=environment, stdout=output, stderr=output,
    ) as fixture:
        try:
            wait_for_readiness(port, fixture)
            verify(port)
            assert get(port, "/shutdown") == (200, b"small reply")
            assert fixture.wait(timeout=5) == 0
        except Exception:
            output.seek(0)
            print(output.read().decode(errors="replace"))
            raise
        finally:
            if fixture.poll() is None:
                fixture.kill()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    parser.add_argument("interpreter", type=Path)
    parser.add_argument("stdlib", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="nilweb-stream-reply-") as temporary:
        for binary in (False, True):
            run(args.compiler.resolve(), args.interpreter.resolve(), args.stdlib.resolve(), binary, Path(temporary))
    print("Fixed-length HEAD, binary bodies, keep-alive pipelines, producer bounds, short streams, and disconnects passed on textual and binary NIL.")
