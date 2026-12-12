"""Reach the Bitinference pool from a CPU-only machine: connect, log in with
your BIN address and receive one job. No GPU, Docker or Pearl install needed."""

import argparse
import sys

from stratum import Stratum


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--address", required=True, help="Mainnet BIN receiving address")
    parser.add_argument("--host", default="pool.bitinference.ai")
    parser.add_argument("--port", type=int, default=3333)
    parser.add_argument("--worker", default="check")
    args = parser.parse_args()
    if not args.address.startswith(("bin1z", "bin1p")):
        parser.error("--address requires a mainnet BIN receiving address")
    with Stratum(args.host, args.port) as stratum:
        stratum.connect(f"{args.address}.{args.worker}")
        print(f"POOL_REACHED {args.host}:{args.port} authorized {args.address}.{args.worker}")
        print(f"JOB_RECEIVED {stratum.job.id} share_bits {stratum.share_bits:08x}")
    print("The pool accepted your address. Mining shares needs an H100 or H200: ./setup.sh --once")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, TimeoutError, ConnectionError, TypeError, KeyError, IndexError) as error:
        sys.exit(f"Could not reach the pool: {error}")
