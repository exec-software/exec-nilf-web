#!/usr/bin/env python3
"""Check that one plaintext and one TLS engine coexist in a single NIL VM."""
from argparse import ArgumentParser
from base64 import b64encode
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from hashlib import sha256
from http.client import HTTPConnection, HTTPSConnection, RemoteDisconnected
from pathlib import Path
import select
import socket
import ssl
import subprocess
from tempfile import TemporaryDirectory
import time

ROOT = Path(__file__).resolve().parents[1]
HOST = "127.0.0.1"


def ports():
    with socket.socket() as plain, socket.socket() as tls:
        plain.bind((HOST, 0))
        tls.bind((HOST, 0))
        return plain.getsockname()[1], tls.getsockname()[1]


def request(port, target, pin=None):
    if pin is None:
        peer = HTTPConnection(HOST, port, timeout=3)
    else:
        peer = HTTPSConnection(HOST, port, timeout=3, context=ssl._create_unverified_context())
    with closing(peer):
        peer.connect()
        if pin is not None:
            observed = "sha256/" + b64encode(sha256(peer.sock.getpeercert(binary_form=True)).digest()).decode()
            assert observed == pin
        peer.request("GET", target, headers={"Connection": "close"})
        response = peer.getresponse()
        assert response.status == 200
        assert response.read().decode() == ("plain" if pin is None else "tls") + target


def verify(interpreter, artifact):
    plain, tls = ports()
    with subprocess.Popen([interpreter, "--no-ai", artifact, "--", str(plain), str(tls)],
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as child:
        try:
            assert select.select([child.stdout], [], [], 5)[0], "Shared fixture never became ready"
            pin = child.stdout.readline().strip()
            assert pin.startswith("sha256/")
            # First let the plaintext poller see a ready, unowned TLS listener.
            request(tls, "/first", pin)
            with ThreadPoolExecutor(max_workers=8) as requests:
                jobs = []
                for count in range(6):
                    jobs.append(requests.submit(request, plain, f"/plain-{count}"))
                    jobs.append(requests.submit(request, tls, f"/tls-{count}", pin))
                for job in jobs:
                    job.result()
                start = time.monotonic()
                deferred = requests.submit(request, tls, "/hold", pin)
                request(plain, "/while-held")
                deferred.result(timeout=3)
                assert time.monotonic() - start >= 0.16
            try:
                request(tls, "/expire", pin)
            except RemoteDisconnected:
                pass
            else:
                raise AssertionError("An unanswered request survived its defer deadline")
            request(plain, "/stop-tls")
            with socket.socket() as peer:
                peer.settimeout(2)
                assert peer.connect_ex((HOST, tls)) != 0
            request(plain, "/still-live")
            request(plain, "/restart-tls")
            request(tls, "/after-restart", pin)
            request(plain, "/end")
            assert child.wait(timeout=5) == 0, child.stderr.read()
        finally:
            if child.poll() is None:
                child.kill()
                child.wait(timeout=5)


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", required=True, type=Path)
    parser.add_argument("--interpreter", required=True, type=Path)
    parser.add_argument("--nilstd", required=True, type=Path)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="nilweb-readiness-") as temporary:
        artifact = Path(temporary) / "shared.nil"
        for options in ([], ["--emit-binary-nil"]):
            subprocess.run([args.compiler, "--quiet", "--no-bundle", *options,
                            "-I", args.nilstd, "-I", ROOT / "src", "-o", artifact,
                            ROOT / "tests/shared-readiness.matrix"], check=True, timeout=30)
            verify(args.interpreter, artifact)
    print("Plain and pinned HTTPS share a VM through parallel traffic and TLS stop/restart.")


if __name__ == "__main__":
    main()
