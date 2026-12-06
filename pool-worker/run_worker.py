"""Mine real Pearl jobs using the upstream dense GEMM and proof builder."""

import argparse
import secrets
import time
from urllib.parse import urlsplit

import torch
from miner_base.block_submission import create_proof
from pearl_gateway.comm.dataclasses import CertificateVersion, MiningJob
from pearl_mining import IncompleteBlockHeader, generate_proof_v3, verify_plain_proof_v3
from vllm_miner import gemm_operators, mining_state
from vllm_miner.config import config

from commitment import bind_commitments, check_domains
from stratum import Stratum, compact_target


class MiningState:
    def __init__(self):
        self.job = None
        self.hit = None

    def get_mining_job(self):
        return self.job

    def schedule_status_check(self, event, check):
        event.synchronize()
        check(self.save_hit)

    def save_hit(self, opened, job):
        self.hit = (opened, job)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--pool", default="stratum+tcp://pool.bitinference.ai:3333")
    parser.add_argument("--address", help="Mainnet BIN receiving address")
    parser.add_argument("--worker", default="gpu")
    parser.add_argument("--once", action="store_true", help="Stop after an accepted share")
    parser.add_argument("--preflight", action="store_true")
    args = parser.parse_args()
    if args.preflight:
        assert compact_target(0x1b00ffff) == 0xffff << 192
        assert CertificateVersion(3).uses_salted_seeds
        print("Import, compact target and certificate version preflight passed")
        return

    endpoint = urlsplit(args.pool)
    if endpoint.scheme != "stratum+tcp" or not endpoint.hostname or not endpoint.port or endpoint.username:
        parser.error("--pool requires a stratum+tcp://host:port URL")
    if not args.address or not args.address.startswith(("bin1z", "bin1p")):
        parser.error("--address requires a mainnet BIN receiving address")
    worker = f"{args.address}.{args.worker}"

    if not torch.cuda.is_available() or torch.cuda.device_count() != 1:
        raise RuntimeError("Expected exactly one CUDA device")
    device = torch.cuda.get_device_name(0)
    if torch.cuda.get_device_capability(0) != (9, 0):
        raise RuntimeError(f"Expected a Hopper CUDA device, got {device}")
    check_domains()
    print(f"GPU_VERIFIED {device}", flush=True)
    mining_state.init_pinned_pool()
    state = MiningState()
    gemm_operators.get_async_manager = lambda: state
    gemm_operators.commitment_hash_from_merkle_roots = bind_commitments

    m, n, k = 2048, 8192, 4096
    if config.settings.noise_rank != 128:
        raise RuntimeError("Expected rank 128")
    scale_a = torch.ones(m, dtype=torch.float32, device="cuda")
    scale_b = torch.ones(n, dtype=torch.float32, device="cuda")
    random = torch.Generator(device="cuda").manual_seed(secrets.randbits(63))
    started = time.monotonic()
    attempts = 0
    previous_submission = None
    while True:
        try:
            with Stratum(endpoint.hostname, endpoint.port) as stratum:
                stratum.connect(worker)
                current = None
                while True:
                    stratum.read(0)
                    job = stratum.job
                    if job != current:
                        current = job
                        state.job = MiningJob(job.header, compact_target(job.share_bits), CertificateVersion(3))
                    if job.child == previous_submission:
                        stratum.read(1)
                        continue
                    a = torch.randint(-64, 65, (m, k), dtype=torch.int8, device="cuda", generator=random)
                    b = torch.randint(-64, 65, (n, k), dtype=torch.int8, device="cuda", generator=random)
                    gemm_operators.pearl_gemm_noisy(a, b, scale_a, scale_b, torch.bfloat16)
                    attempts += 1
                    if attempts % 256 == 0:
                        print(f"GPU_GEMMS {attempts} elapsed {time.monotonic() - started:.2f}", flush=True)
                    if state.hit is None:
                        continue
                    opened, mining_job = state.hit
                    state.hit = None
                    assert mining_job.incomplete_header_bytes == job.header
                    header = IncompleteBlockHeader.from_bytes(job.header)
                    plain = create_proof(opened, job.header)
                    valid, reason = verify_plain_proof_v3(header, plain, job.share_bits)
                    if not valid:
                        raise RuntimeError(f"GPU hit rejected by Pearl at share target: {reason}")
                    print(f"GPU_HIT BIN {job.child} attempts {attempts}", flush=True)
                    proof = generate_proof_v3(header, plain)
                    parent_hash, certificate = job.certificate(proof)
                    print(f"SHARE_SUBMIT BIN {job.child} PEARL {parent_hash}", flush=True)
                    accepted = stratum.call(
                        "mining.submit", [worker, job.id, job.extra2, job.ntime, certificate], timeout=45
                    )
                    print(f"SHARE_RESULT {accepted} BIN {job.child} PEARL {parent_hash}", flush=True)
                    if accepted:
                        previous_submission = job.child
                        if args.once:
                            return
        except (ConnectionError, OSError) as error:
            print(f"STRATUM_RECONNECT {error}", flush=True)
            time.sleep(2)


if __name__ == "__main__":
    main()
