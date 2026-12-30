"""Exercise the NIL WebSocket client against an independently framed loopback peer."""

import argparse
from base64 import b64decode, b64encode
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha1
from pathlib import Path
import socket
import ssl
import subprocess
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
GUID = b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


def invoke(interpreter, artifact, mode, host, port, trust=""):
    response = subprocess.run(
        [str(interpreter), "--no-ai", str(artifact), "--", mode, host, str(port), str(trust)],
        timeout=9, capture_output=True, text=True,
    )
    assert response.returncode == 0 and response.stdout.strip() == mode, (
        mode, response.returncode, response.stdout, response.stderr,
    )


def exact(connection, length):
    data = bytearray()
    while len(data) < length:
        chunk = connection.recv(length - len(data))
        assert chunk, "peer disconnected in a frame"
        data.extend(chunk)
    return bytes(data)


def client_frame(connection):
    flags, marker = exact(connection, 2)
    assert flags & 0xF0 == 0x80 and marker & 0x80, (flags, marker)
    length = marker & 0x7F
    if length in (126, 127):
        length = int.from_bytes(exact(connection, 2 if length == 126 else 8), "big")
    assert length <= 131072
    key = exact(connection, 4)
    data = exact(connection, length)
    return flags & 0x0F, bytes(byte ^ key[index % 4] for index, byte in enumerate(data)), key


def server_frame(opcode, payload, final=True):
    first = (0x80 if final else 0) | opcode
    length = len(payload)
    if length < 126:
        return bytes((first, length)) + payload
    size = 2 if length < 65536 else 8
    return bytes((first, 126 if size == 2 else 127)) + length.to_bytes(size, "big") + payload


def receive_upgrade(connection, authority):
    data = bytearray()
    while not data.endswith(b"\r\n\r\n"):
        packet = connection.recv(4096)
        assert packet and len(data) + len(packet) <= 16384, "incomplete or oversized handshake"
        data.extend(packet)
    method, *fields = bytes(data[:-4]).split(b"\r\n")
    headers = dict(field.split(b": ", 1) for field in fields)
    assert method == b"GET /audio?model=fixture%20v1 HTTP/1.1"
    assert headers == {
        b"Host": authority.encode(), b"Connection": b"Upgrade", b"Upgrade": b"websocket",
        b"Sec-WebSocket-Version": b"13", b"Sec-WebSocket-Key": headers[b"Sec-WebSocket-Key"],
        b"X-Fixture": b"private",
    }
    key = headers[b"Sec-WebSocket-Key"]
    assert len(b64decode(key, validate=True)) == 16 and len(key) == 24
    return key, b64encode(sha1(key + GUID).digest())


def exercise_batch(connection, mode, header):
    connection.sendall(header + b"\r\n")
    closing = b"\x03\xe8"
    large = "é".encode() * 65536
    masks = set()

    def frame():
        opcode, data, key = client_frame(connection)
        assert key not in masks, "batch frames must use independent masks"
        masks.add(key)
        return opcode, data

    if mode == "batch-cancel":
        assert connection.recv(1) == b""
        return
    if mode == "batch-close":
        assert frame() == (8, closing)
        connection.sendall(server_frame(8, closing))
    else:
        if mode in ("batch", "batch-tls"):
            expected = ["one", "", "三", "four", "five", "six", "seven", "eight"]
            assert [frame() for _ in expected] == [(1, item.encode()) for item in expected]
            assert [frame(), frame()] == [(2, large), (2, b"\x00\xffA")]
        elif mode == "batch-reject":
            assert frame() == (1, b"only-admitted")
        elif mode == "batch-discard":
            assert [frame(), frame()] == [(2, large), (1, b"fresh")]
        else:
            assert frame() == (2, b"lead")
            if mode == "batch-peer-close":
                connection.sendall(server_frame(8, closing))
                current = frame()
                if current == (2, large):  # The transport may already own the next frame.
                    current = frame()
                assert current == (8, closing), current
                assert connection.recv(1) == b""
                return
            connection.sendall(server_frame(9, b"batch ping"))
            boundary = [frame(), frame()]
            assert sorted(boundary) == [(2, large), (10, b"batch ping")], boundary
            assert frame() == (2, b"tail")
        connection.sendall(server_frame(8, closing))
        assert frame() == (8, closing)
    assert connection.recv(1) == b""


def exercise_peer(connection, mode, authority):
    connection.settimeout(6)
    if mode == "cancel-opening":
        assert connection.recv(1) == b""
        return None
    key, accepted = receive_upgrade(connection, authority)
    if mode == "timeout":
        assert connection.recv(1) == b""
        return key
    upgrade = b"HTTP/1.1 101 Switching Protocols\r\nuPgRaDe: WebSocket\r\nConnection: keep-alive, UpGrAdE\r\n"
    header = upgrade + b"Sec-WebSocket-Accept:\t" + accepted + b" \r\n"
    if mode.startswith("batch"):
        exercise_batch(connection, mode, header)
    elif mode == "bad-accept":
        connection.sendall(upgrade + b"Sec-WebSocket-Accept: different\r\n\r\n")
    elif mode == "bad-status":
        connection.sendall(b"HTTP/1.1 307 Temporary Redirect\r\nLocation: ws://example.invalid/\r\n\r\n")
    elif mode == "bad-headers":
        connection.sendall(header + b"Sec-WebSocket-Extensions: permessage-deflate\r\n\r\n")
    elif mode == "oversized-headers":
        connection.sendall(header + b"X-Fill:" + b"a" * 16384 + b"\r\n\r\n")
    elif mode in ("local-close", "close-timeout"):
        connection.sendall(header + b"\r\n")
        opcode, data, _ = client_frame(connection)
        assert (opcode, data) == (8, b"\x03\xe8")
        if mode == "local-close":
            connection.sendall(server_frame(8, data))
    elif mode in ("large", "bad-text", "bad-close", "masked", "continuation"):
        invalid = {
            "large": server_frame(2, b"o" * 33), "bad-text": server_frame(1, b"\xed\xa0\x80"),
            "bad-close": server_frame(8, b"\x03\xed"), "masked": b"\x81\x81",
            "continuation": server_frame(0, b"orphan"),
        }
        connection.sendall(header + b"\r\n" + invalid[mode])
    else:
        text = "aé🎵".encode()
        entry = header + b"\r\n" + server_frame(1, text[:2], final=False) + server_frame(9, b"ping")
        connection.sendall(entry[:72])
        time.sleep(0.03)
        connection.sendall(entry[72:])
        connection.sendall(server_frame(0, text[2:]) + server_frame(2, b"\x00\xffA"))
        observed = {}
        masks = set()
        for _ in range(3):
            opcode, data, mask = client_frame(connection)
            assert opcode not in observed
            observed[opcode] = data
            masks.add(mask)
        assert observed == {1: b"first", 2: "é".encode() * 65536, 10: b"ping"}
        assert len(masks) == 3, "fresh client frames reused a mask"
        close = b"\x03\xe8ok"
        connection.sendall(server_frame(8, close))
        opcode, data, mask = client_frame(connection)
        assert (opcode, data) == (8, close) and mask not in masks
    assert connection.recv(1) == b"", mode
    return key


def serve(listener, mode, host, context):
    raw, _ = listener.accept()
    host_field = f"[{host}]" if ":" in host else host
    authority = f"{host_field}:{listener.getsockname()[1]}"
    with raw:
        raw.settimeout(6)
        if context is None:
            return exercise_peer(raw, mode, authority)
        try:
            connection = context.wrap_socket(raw, server_side=True)
        except ssl.SSLError:
            if mode in ("untrusted", "wrong-name"):
                return None
            raise
        with connection:
            if mode in ("untrusted", "wrong-name"):
                assert connection.recv(1) == b"", "failed TLS validation disclosed an application header"
                return None
            return exercise_peer(connection, mode, authority)


def observed_case(interpreter, artifact, mode, host="127.0.0.1", context=None, trust="", family=socket.AF_INET):
    with socket.socket(family, socket.SOCK_STREAM) as listener:
        listener.bind(("::1" if family == socket.AF_INET6 else "127.0.0.1", 0))
        listener.listen()
        listener.settimeout(4)
        with ThreadPoolExecutor(max_workers=1) as executor:
            peer = executor.submit(serve, listener, mode, host, context)
            invoke(interpreter, artifact, mode, host, listener.getsockname()[1], trust)
            return peer.result(timeout=8)


def run(args, directory):
    seen_keys = set()
    certificate = directory / "test-ca.pem"
    key = directory / "test-ca.key"
    subprocess.run(
        ["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2",
         "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost",
         "-out", certificate, "-keyout", key],
        check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=15,
    )
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.minimum_version = ssl.TLSVersion.TLSv1_2
    tls.load_cert_chain(certificate, key)
    for flags in ([], ["--emit-binary-nil"]):
        artifact = directory / "client.nil"
        parser = directory / "framing.nil"
        batch = directory / "batch.nil"
        for source, output in ((ROOT / "tests/websocket-client.matrix", artifact),
                               (ROOT / "tests/websocket-batch.matrix", batch),
                               (ROOT / "tests/nilweb/tests/websocket_wire.ny", parser)):
            subprocess.run(
                [args.compiler, "--quiet", "--no-bundle", *flags, "-I", args.stdlib,
                 "-I", ROOT / "src", "-o", output, source],
                check=True, timeout=60,
            )
        subprocess.run([args.interpreter, "--no-ai", parser], check=True, timeout=10)
        invoke(args.interpreter, artifact, "policy", "localhost", 1)
        nonces = (
            observed_case(args.interpreter, artifact, mode)
            for mode in ("exchange", "bad-accept", "bad-status", "bad-headers", "oversized-headers", "masked",
                         "large", "bad-text", "bad-close", "continuation", "timeout", "cancel-opening",
                         "local-close", "close-timeout")
        )
        for nonce in nonces:
            if nonce is not None:
                assert nonce not in seen_keys
                seen_keys.add(nonce)
        for mode, host, trust in (("wss", "localhost", certificate), ("untrusted", "localhost", ""),
                                  ("wrong-name", "127.0.0.1", certificate)):
            nonce = observed_case(args.interpreter, artifact, mode, host, tls, trust)
            if nonce is not None:
                assert nonce not in seen_keys
                seen_keys.add(nonce)
        for mode in ("batch", "batch-reject", "batch-control", "batch-discard", "batch-peer-close", "batch-close", "batch-cancel"):
            observed_case(args.interpreter, batch, mode)
        observed_case(args.interpreter, batch, "batch-tls", "localhost", tls, certificate)
        try:
            with socket.socket(socket.AF_INET6, socket.SOCK_STREAM) as probe:
                probe.bind(("::1", 0))
        except OSError:
            print("IPv6 loopback unavailable")
        else:
            observed_case(args.interpreter, artifact, "exchange", "::1", family=socket.AF_INET6)
        print(f"{'binary' if flags else 'textual'} NIL WebSocket framing and loopback/TLS wire checks passed", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    parser.add_argument("interpreter", type=Path)
    parser.add_argument("stdlib", type=Path)
    with tempfile.TemporaryDirectory(prefix="nil-websocket-") as temp:
        run(parser.parse_args(), Path(temp))
