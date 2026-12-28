#!/usr/bin/env python3
"""Exercise the TLS-aware HTTP engine with an ephemeral pinned loopback certificate."""

import argparse
from contextlib import contextmanager
import hashlib
import hmac
import os
from pathlib import Path
import socket
import ssl
import subprocess
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
HOST = "127.0.0.1"
WIDTH = 4194307
BLOCK = b"0123456789ABCDEF" * 4096


def create_identity(directory, openssl):
    cert, key = directory / "loopback.pem", directory / "loopback.key"
    subprocess.run([openssl, "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                    "-subj", "/CN=NIL Web loopback fixture", "-addext", "subjectAltName=IP:127.0.0.1",
                    "-keyout", str(key), "-out", str(cert)], check=True, capture_output=True, timeout=10)
    key.chmod(0o600)
    der = ssl.PEM_cert_to_DER_cert(cert.read_text(encoding="ascii"))
    return cert, key, hashlib.sha256(der).digest()


def reserve_port():
    with socket.socket() as reserved:
        reserved.bind((HOST, 0))
        return reserved.getsockname()[1]


def connect(port, process):
    deadline = time.monotonic() + 6
    while time.monotonic() < deadline and process.poll() is None:
        try:
            return socket.create_connection((HOST, port), timeout=5)
        except ConnectionRefusedError:
            time.sleep(0.035)
    raise AssertionError(f"TLS engine failed to open, interpreter status {process.poll()}")


@contextmanager
def pinned(port, cafile, fingerprint, *, version=ssl.TLSVersion.TLSv1_3):
    context = ssl.create_default_context(cafile=str(cafile))
    context.minimum_version = version
    context.maximum_version = version
    with socket.create_connection((HOST, port), timeout=5) as raw:
        with context.wrap_socket(raw, server_hostname=HOST, suppress_ragged_eofs=False) as stream:
            actual = hashlib.sha256(stream.getpeercert(binary_form=True)).digest()
            if not hmac.compare_digest(actual, fingerprint):
                raise ValueError("TLS leaf pin mismatch")
            yield stream


def request(path, *, method="GET", closing=True):
    header = "Connection: close\r\n" if closing else ""
    return f"{method} {path} HTTP/1.1\r\nHost: 127.0.0.1\r\n{header}\r\n".encode()


def headers(reader):
    assert reader.readline() == b"HTTP/1.1 200 OK\r\n"
    fields = {}
    for line in reader:
        if line == b"\r\n":
            return fields
        name, value = line.rstrip(b"\r\n").split(b": ", 1)
        fields[name.lower()] = value
    raise AssertionError("incomplete response headers")


def response(reader, expected):
    fields = headers(reader)
    assert int(fields[b"content-length"]) == len(expected)
    assert reader.read(len(expected)) == expected


def finish(stream, reader):
    assert reader.read(1) == b"", "the TLS socket must end after its final HTTP response"
    reader.close()
    stream.unwrap().close()


def check(port, cert, fingerprint, process):
    handshake_start = time.monotonic()
    with connect(port, process) as stalled:
        with socket.create_connection((HOST, port), timeout=3) as plaintext:
            plaintext.sendall(request("/must-stay-encrypted"))
            try:
                assert b"HTTP/" not in plaintext.recv(256)
            except ConnectionResetError:
                pass

        try:
            with pinned(port, cert, bytes(32)):
                raise AssertionError("the fixture accepted a mismatched certificate pin")
        except ValueError as mismatch:
            assert str(mismatch) == "TLS leaf pin mismatch"

        with pinned(port, cert, fingerprint, version=ssl.TLSVersion.TLSv1_2) as reader_peer:
            reader_peer.sendall(request("/first", closing=False) + request("/second"))
            with reader_peer.makefile("rb") as reader:
                response(reader, b"/first")
                response(reader, b"/second")
                finish(reader_peer, reader)

        with pinned(port, cert, fingerprint) as slow:
            slow.sendall(request("/stream", closing=False) + request("/tail"))
            with slow.makefile("rb") as slow_reader:
                fields = headers(slow_reader)
                assert int(fields[b"content-length"]) == WIDTH
                with pinned(port, cert, fingerprint) as fast:
                    fast.sendall(request("/stream", method="HEAD", closing=False) + request("/parallel"))
                    with fast.makefile("rb") as fast_reader:
                        assert int(headers(fast_reader)[b"content-length"]) == WIDTH
                        response(fast_reader, b"/parallel")
                        finish(fast, fast_reader)
                remaining = WIDTH
                while remaining:
                    width = min(len(BLOCK), remaining)
                    assert slow_reader.read(width) == BLOCK[:width]
                    remaining -= width
                response(slow_reader, b"/tail")
                finish(slow, slow_reader)

        # The engine may otherwise wait 12 seconds for I/O. Its TLS handshake
        # deadline must wake that wait and close a peer that sent no bytes.
        stalled.settimeout(6)
        assert stalled.recv(1) == b""
        assert time.monotonic() - handshake_start >= 4

        # A peer can consume close-notify without acknowledging it. Watch the
        # duplicate descriptor for actual TCP EOF after the shutdown deadline.
        with pinned(port, cert, fingerprint) as linger:
            closing = time.monotonic()
            linger.sendall(request("/closing"))
            with linger.makefile("rb") as reader:
                response(reader, b"/closing")
                assert reader.read(1) == b""
            with socket.socket(fileno=os.dup(linger.fileno())) as wire:
                wire.settimeout(4)
                assert wire.recv(1) == b""
            assert time.monotonic() - closing >= 1.5

        with pinned(port, cert, fingerprint) as stop:
            stop.sendall(request("/shutdown"))
            with stop.makefile("rb") as reader:
                response(reader, b"/shutdown")
                finish(stop, reader)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, required=True)
    parser.add_argument("--interpreter", type=Path, required=True)
    parser.add_argument("--stdlib", type=Path, required=True)
    parser.add_argument("--openssl", default="openssl")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="nil-web-tls-") as temporary:
        directory = Path(temporary)
        cert, key, fingerprint = create_identity(directory, args.openssl)
        for binary in (False, True):
            artifact = directory / ("https-binary.nil" if binary else "https-text.nil")
            flags = ["--emit-binary-nil"] if binary else []
            subprocess.run([str(args.compiler), "--quiet", "--no-bundle", *flags, "-I", str(args.stdlib),
                            "-I", str(ROOT / "src"), "--output", str(artifact), str(ROOT / "tests/tls-server.matrix")],
                           check=True, timeout=15)
            port = reserve_port()
            with subprocess.Popen([str(args.interpreter), "--no-ai", str(artifact), "--", str(port), str(cert), str(key)],
                                  cwd=directory, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as server:
                try:
                    check(port, cert, fingerprint, server)
                    output, error = server.communicate(timeout=6)
                    assert (server.returncode, output, error) == (0, "", "")
                finally:
                    if server.poll() is None:
                        server.kill()
    print("Pinned HTTPS framing, read-only HEAD, fixed-length streaming, TLS deadlines and session isolation passed on both NIL encodings.")


if __name__ == "__main__":
    main()
