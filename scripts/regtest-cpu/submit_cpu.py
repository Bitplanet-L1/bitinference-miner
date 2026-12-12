"""Regtest controller for a CPU worker: keep one Stratum session open, hand the job
to the CPU worker, submit its V4 certificate and record both block hashes.

Usage: submit_cpu.py PEARL_ADDRESS RUN_DIR WORKER_COMMAND..."""
from hashlib import sha256
import json
from pathlib import Path
import socket
import struct
import subprocess
import sys

def hash256(data):
    return sha256(sha256(data).digest()).digest()


def run(address, root, worker_command):
    pool_template = json.loads((root / "pearl-template.json").read_text())
    if not address.startswith("rprl1") or pool_template["height"] != 1:
        raise ValueError("Use a Pearl regtest payout address and the height-1 template")
    parent, = pool_template["ancestorheaders"]
    aux = json.loads((root / "bin-candidate.json").read_text())
    with socket.create_connection(("127.0.0.1", 3333), timeout=10) as sock, sock.makefile("rwb") as io:
        def read():
            line = io.readline()
            if not line:
                raise RuntimeError("Pool closed the Stratum session")
            return json.loads(line)

        def rpc(id_, method, params):
            io.write((json.dumps(dict(id=id_, method=method, params=params)) + "\n").encode())
            io.flush()
            while (reply := read()).get("id") != id_:
                pass
            if reply.get("error") is not None:
                raise RuntimeError(reply["error"])
            return reply["result"]

        worker = address + ".dual-proof"
        _, nonce1, nonce2_size = rpc(1, "mining.subscribe", [])
        if nonce2_size != 4:
            raise ValueError("Expected a four-byte Stratum extranonce2")
        nonce2 = "00" * nonce2_size
        if rpc(2, "mining.authorize", [worker, "x"]) is not True:
            raise RuntimeError("Pool refused the regtest worker")
        share = read()
        notify = read()
        if share["method"] != "mining.set_difficulty" or notify["method"] != "mining.notify":
            raise ValueError("Expected the share target followed by a mining job")
        params = notify["params"]
        if len(params) != 10 or params[9] != 4:
            raise ValueError("Expected a ten-field Pearl V4 pool job")
        bits, = share["params"]
        if not int(params[6], 16) == bits == int(aux["bits"], 16) == 0x1e010000:
            raise ValueError("Expected one regtest target for the share and both chains")
        if hash256(bytes.fromhex(parent))[::-1].hex() != params[1]:
            raise ValueError("Pearl template ancestor differs from the pool job's parent")
        coinbase = bytes.fromhex(params[2] + nonce1 + nonce2 + params[3])
        commitment = b"BINM" + struct.pack("<I", aux["chainid"]) + bytes.fromhex(aux["hash"])[::-1]
        if coinbase.count(commitment) != 1:
            raise ValueError("Expected exactly one commitment to the recorded BIN candidate")
        merkle=hash256(coinbase)
        for sibling in params[4]:
            merkle=hash256(merkle+bytes.fromhex(sibling))
        header=struct.pack("<I",int(params[5],16))+bytes.fromhex(params[1])[::-1]+merkle+struct.pack("<II",int(params[7],16),bits)
        (root/"job.json").write_text(json.dumps(dict(header=header.hex(),parent=parent,notify=params)))
        print("Validated V4 job",params[0],aux["hash"],flush=True)
        sock.settimeout(1800)
        sealed,certhex=subprocess.check_output([*worker_command,header.hex(),parent],text=True).strip().splitlines()[-2:]
        cert_bytes=bytes.fromhex(certhex)
        assert sealed.startswith(header.hex()) and hash256(bytes.fromhex(sealed))==cert_bytes[4:36]
        (root / "certificate.hex").write_text(cert_bytes.hex() + "\n")
        (root / "submission.json").write_text(json.dumps(dict(
            job_id=params[0], ntime=params[7], nonce1=nonce1, nonce2=nonce2,
            certificate_sha256=sha256(cert_bytes).hexdigest(),
            pearl_hash=cert_bytes[4:36][::-1].hex(), bin_hash=aux["hash"],
            parent_header=sealed,
            pearl_ancestor=parent, proof_commitment=sealed[152:],
            unsigned_coinbase=coinbase.hex(), notify=params, share_bits=bits,
        ), indent=2) + "\n")
        result = rpc(3, "mining.submit", [worker, params[0], nonce2, params[7], cert_bytes.hex()])
        print("Stratum result", result, flush=True)
        if result is not True:
            raise RuntimeError("Pool rejected the V4 certificate")


if __name__ == "__main__":
    run(sys.argv[1], Path(sys.argv[2]), sys.argv[3:])
