"""A single-worker client for the pool's dense Pearl V3 protocol."""

import hashlib
import json
import secrets
import select
import socket
import struct
import time
from dataclasses import dataclass


def hash256(data):
    return hashlib.sha256(hashlib.sha256(data).digest()).digest()


def compact_target(bits):
    exponent, mantissa = bits >> 24, bits & 0x7fffff
    if not (3 <= exponent <= 32 and mantissa and not bits & 0x800000):
        raise ValueError(f"Invalid compact target {bits:08x}")
    return mantissa << (8 * (exponent - 3))


@dataclass(frozen=True)
class Job:
    id: str
    header: bytes
    extra2: str
    ntime: str
    share_bits: int
    child: str

    @classmethod
    def parse(cls, params, extra1, share_bits):
        job_id, prev, first, second, branches, version, bits, ntime, _, cert_version = params
        if cert_version != 3:
            raise ValueError(f"Expected Pearl V3, received certificate type {cert_version}")
        extra2 = secrets.token_hex(4)
        coinbase = bytes.fromhex(first + extra1 + extra2 + second)
        marker = coinbase.find(b"BINM" + struct.pack("<I", 1112100429))
        if marker < 0 or len(coinbase) < marker + 40:
            raise ValueError("No BIN commitment in Pearl coinbase")
        child = coinbase[marker + 8:marker + 40][::-1].hex()
        root = hash256(coinbase)
        for branch in branches:
            root = hash256(root + bytes.fromhex(branch))
        header = (
            struct.pack("<I", int(version, 16))
            + bytes.fromhex(prev)[::-1] + root
            + struct.pack("<II", int(ntime, 16), int(bits, 16))
        )
        assert len(header) == 76
        compact_target(share_bits)
        return cls(job_id, header, extra2, ntime, share_bits, child)

    def certificate(self, proof):
        version = struct.pack("<I", 3)
        public, proof_bytes = bytes(proof.public_data), bytes(proof.proof_data)
        if len(public) != 164:
            raise ValueError(f"Expected 164-byte dense public input, received {len(public)}")
        parent_header = self.header + hash256(version + public)
        certificate = (
            version + hash256(parent_header)
            + struct.pack("<I", len(public)) + public
            + struct.pack("<I", len(proof_bytes)) + proof_bytes
        )
        return hash256(parent_header)[::-1].hex(), certificate.hex()


class Stratum:
    def __init__(self, host, port):
        self.socket = socket.create_connection((host, port), timeout=8)
        self.socket.settimeout(8)
        self.buffer = bytearray()
        self.responses = {}
        self.extra1 = None
        self.share_bits = None
        self.job = None
        self.next_id = 1

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.socket.close()

    def read(self, timeout):
        readable, _, _ = select.select([self.socket], [], [], timeout)
        if not readable:
            return
        chunk = self.socket.recv(65536)
        if not chunk:
            raise ConnectionError("Stratum disconnected")
        self.buffer.extend(chunk)
        if len(self.buffer) > 1048576:
            raise ValueError("Stratum response exceeded 1 MiB")
        while (end := self.buffer.find(b"\n")) >= 0:
            message = json.loads(self.buffer[:end])
            del self.buffer[:end + 1]
            method = message.get("method")
            if method == "mining.set_difficulty":
                self.share_bits, = message["params"]
            elif method == "mining.notify":
                self.job = Job.parse(message["params"], self.extra1, self.share_bits)
                print(f"STRATUM_JOB {self.job.id} BIN {self.job.child} bits {self.share_bits:08x}", flush=True)
            elif message.get("id") is not None:
                self.responses[message["id"]] = message

    def call(self, method, params, timeout=15):
        identifier = self.next_id
        self.next_id += 1
        request = json.dumps({"id": identifier, "method": method, "params": params})
        self.socket.sendall((request + "\n").encode())
        expires = time.monotonic() + timeout
        while identifier not in self.responses:
            remaining = expires - time.monotonic()
            if remaining <= 0:
                raise TimeoutError(f"Stratum {method} timed out")
            self.read(remaining)
        reply = self.responses.pop(identifier)
        if reply.get("error"):
            raise ValueError(f"Stratum {method}: {reply['error']}")
        return reply.get("result")

    def connect(self, worker):
        _, self.extra1, nonce_length = self.call("mining.subscribe", [])
        if nonce_length != 4 or not self.call("mining.authorize", [worker, "x"]):
            raise ValueError("Stratum authorization or extranonce format failed")
        expires = time.monotonic() + 30
        while self.job is None:
            remaining = expires - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("The pool sent no Pearl V3 job")
            self.read(remaining)
