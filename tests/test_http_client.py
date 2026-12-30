"""Real-wire checks for the Matrix loopback HTTP client, using owned listeners."""

import argparse
from base64 import b64encode
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from pathlib import Path
import socket
import ssl
import struct
import subprocess
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]


def request_parts(connection):
    wire = bytearray()
    while b"\r\n\r\n" not in wire:
        chunk = connection.recv(4096)
        assert chunk, "client closed before completing the request head"
        wire.extend(chunk)
        assert len(wire) < 16384
    head, _, body = bytes(wire).partition(b"\r\n\r\n")
    data = bytearray(body)
    lines = head.split(b"\r\n")
    headers = dict(line.split(b": ", 1) for line in lines[1:])
    wanted = int(headers.get(b"Content-Length", b"0"))
    while len(data) < wanted:
        chunk = connection.recv(min(4096, wanted - len(data)))
        assert chunk, "client closed before completing the request body"
        data.extend(chunk)
    return lines[0], headers, data


def peer(listener, mode, wav):
    connection, _ = listener.accept()
    with connection:
        connection.settimeout(8)
        method, headers, request = request_parts(connection)
        assert headers[b"Host"] == f"127.0.0.1:{listener.getsockname()[1]}".encode()
        assert headers[b"Connection"] == b"close"
        assert headers[b"Accept-Encoding"] == b"identity"
        if mode in ("transfer", "put-transfer"):
            verb = b"PUT" if mode == "put-transfer" else b"POST"
            assert method == verb + b" /echo?example=1 HTTP/1.1"
            assert headers[b"Content-Type"] == b"application/octet-stream"
            assert request == "é".encode() * 131072
            connection.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 6\r\n\r\n\xc3")
            time.sleep(0.04)
            connection.sendall(b"\xa9data")
        elif mode == "multipart":
            boundary = b"nil-synthetic-wire-fixture"
            assert method == b"POST /v1/audio/transcriptions HTTP/1.1"
            assert headers[b"Content-Type"] == b"multipart/form-data; boundary=" + boundary
            assert int(headers[b"Content-Length"]) == len(request)
            expected = b"--" + boundary + b'\r\nContent-Disposition: form-data; name="file"; filename="fixture.wav"\r\n'
            expected += b"Content-Type: audio/wav\r\n\r\n" + wav + b"\r\n--" + boundary + b"--\r\n"
            assert request == expected, "multipart bytes changed in transit"
            connection.sendall(b"HTTP/1.1 204 No Content\r\n\r\n")
        else:
            assert method == b"GET / HTTP/1.1" and not request
            assert connection.recv(1) == b"", f"{mode} did not close the upstream socket"


def invoke(interpreter, artifact, mode, port, argument=None):
    arguments = [mode, str(port)]
    if argument is not None:
        arguments.append(str(argument))
    completed = subprocess.run(
        [str(interpreter), "--no-ai", str(artifact), "--", *arguments],
        timeout=12, capture_output=True, text=True, check=False,
    )
    assert completed.returncode == 0 and completed.stdout.strip() == mode, (
        mode, completed.returncode, completed.stdout, completed.stderr
    )


def pinned_peer(listener, context, mode):
    raw, _ = listener.accept()
    with raw, context.wrap_socket(raw, server_side=True) as connection:
        connection.settimeout(6)
        if mode == "pinned-reject":
            assert connection.recv(1) == b"", "A mismatched certificate received application bytes"
            return
        method, headers, body = request_parts(connection)
        assert method == b"POST /v1/test HTTP/1.1"
        assert headers[b"X-Transport-Fixture"] == b"after-handshake"
        assert body == b"fixture-body"
        connection.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nconfirmed")
        try:
            connection.unwrap().close()
        except ssl.SSLError:
            pass


def verified_peer(listener, context, host, rejected, names):
    raw, _ = listener.accept()
    with raw:
        raw.settimeout(6)
        try:
            connection = context.wrap_socket(raw, server_side=True)
        except ssl.SSLError:
            assert rejected
            assert names[-1] == host
            return
        with connection:
            assert names[-1] == host
            if rejected:
                assert connection.recv(1) == b"", "The endpoint received bytes with a mismatched TLS identity"
                return
            method, headers, body = request_parts(connection)
            verb = b"POST" if host == "localhost" else b"PUT"
            assert method == verb + b" /v1/test HTTP/1.1"
            assert headers[b"Host"] == f"{host}:{listener.getsockname()[1]}".encode()
            assert headers[b"X-Transport-Fixture"] == b"after-handshake"
            assert body == b"fixture-body"
            connection.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nconfirmed")
            try:
                connection.unwrap().close()
            except ssl.SSLError:
                pass


def run_pinned(interpreter, artifact, temp):
    certificate, key = temp / "leaf.pem", temp / "leaf.key"
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-subj",
                    "/CN=private pinned fixture", "-addext", "subjectAltName=DNS:localhost,DNS:wire.loopback.invalid",
                    "-out", certificate, "-keyout", key], check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=15)
    leaf = ssl.PEM_cert_to_DER_cert(certificate.read_text(encoding="ascii"))
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.load_cert_chain(certificate, key)
    matches = "sha256/" + b64encode(sha256(leaf).digest()).decode("ascii")
    mismatches = "sha256/" + b64encode(sha256(b"other leaf").digest()).decode("ascii")
    for mode, pin in (("pinned", matches), ("pinned-reject", mismatches)):
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
            listener.bind(("127.0.0.1", 0))
            listener.listen()
            listener.settimeout(6)
            with ThreadPoolExecutor(max_workers=1) as executor:
                processing = executor.submit(pinned_peer, listener, context, mode)
                invoke(interpreter, artifact, mode, listener.getsockname()[1], pin)
                processing.result(timeout=8)
    names = []
    context.set_servername_callback(lambda _, server_name, __: names.append(server_name))
    for mode, host, rejected in (("verified-name", "localhost", False),
                                 ("verified-address", "wire.loopback.invalid", False),
                                 ("verified-address-reject", "wrong.loopback.invalid", True)):
        with socket.create_server(("127.0.0.1", 0)) as listener:
            listener.settimeout(6)
            with ThreadPoolExecutor(max_workers=1) as executor:
                processing = executor.submit(verified_peer, listener, context, host, rejected, names)
                invoke(interpreter, artifact, mode, listener.getsockname()[1], certificate)
                processing.result(timeout=8)

    with socket.create_server(("127.0.0.1", 0)) as listener:
        invoke(interpreter, artifact, "verified-no-fallback", listener.getsockname()[1], certificate)
        listener.setblocking(False)
        try:
            incoming, _ = listener.accept()
        except BlockingIOError:
            pass
        else:
            incoming.close()
            raise AssertionError("A nonnumeric dial address reached the loopback listener")


def run_profile(compiler, interpreter, stdlib, temp, binary, pinned_tls):
    artifact = temp / ("wire-client-binary.nil" if binary else "wire-client.nil")
    flags = ["--emit-binary-nil"] if binary else []
    subprocess.run(
        [str(compiler), "--quiet", "--no-bundle", *flags, "-I", str(stdlib),
         "-I", str(ROOT / "src"), "-o", str(artifact),
         str(ROOT / "tests" / "wire-client.matrix")],
        check=True, timeout=60,
    )
    data = bytes(range(256)) * 2500
    wav = b"RIFF" + struct.pack("<I", len(data) + 36) + b"WAVEfmt "
    wav += struct.pack("<IHHIIHH", 16, 1, 1, 16000, 32000, 2, 16) + b"data" + struct.pack("<I", len(data)) + data
    fixture = temp / "synthetic-voice.wav"
    fixture.write_bytes(wav)
    for mode in ("transfer", "put-transfer", "multipart", "cancelled", "deadline", "refused"):
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
            listener.settimeout(8)
            listener.bind(("127.0.0.1", 0))
            port = listener.getsockname()[1]
            if mode == "refused":
                # Reserve the port without listening so another test cannot take it.
                invoke(interpreter, artifact, mode, port)
                continue
            listener.listen(3)
            with socket.socket() as probe:
                probe.bind(("127.0.0.1", 0))
                watch_port = probe.getsockname()[1]
            with ThreadPoolExecutor(max_workers=1) as executor:
                future = executor.submit(peer, listener, mode, wav)
                argument = watch_port if mode in ("transfer", "put-transfer") else fixture if mode == "multipart" else None
                invoke(interpreter, artifact, mode, port, argument)
                future.result(timeout=8)
    if pinned_tls:
        run_pinned(interpreter, artifact, temp)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    parser.add_argument("interpreter", type=Path)
    parser.add_argument("stdlib", type=Path)
    parser.add_argument("--pinned-tls", action="store_true", help="Also test the OpenSSL-enabled Linux TLS client")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="nil-http-client-") as temporary:
        for binary in (False, True):
            run_profile(args.compiler, args.interpreter, args.stdlib, Path(temporary), binary, args.pinned_tls)
    print("HTTP loopback, PUT bodies, binary multipart, readiness, and cancellation passed on textual and binary NIL.")
    if args.pinned_tls:
        print("Pinned TLS and verified HTTPS over both DNS and explicit numeric addresses authenticated the original peer.")
