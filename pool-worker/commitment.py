"""Use the unmodified BIN #99 and Pearl V3 CUDA seed kernels."""

import ctypes
from pathlib import Path
import struct

from blake3 import blake3
import torch


lib = ctypes.CDLL(str(Path(__file__).with_name("libcommitment.so")))
for kernel in (lib.bind_bin, lib.bind_pearl):
    kernel.argtypes = [ctypes.c_void_p] * 5 + [ctypes.c_uint, ctypes.c_uint, ctypes.c_void_p]
    kernel.restype = ctypes.c_int


def run_kernel(kernel, a, b, key, seed_a, seed_b, m, n):
    buffers = (a, b, key, seed_a, seed_b)
    stream = torch.cuda.current_stream(a.device).cuda_stream
    error = kernel(*(tensor.data_ptr() for tensor in buffers), m, n, stream)
    if error:
        raise RuntimeError(f"CUDA seed kernel failed with code {error}")


def bind_commitments(a, b, key, seed_a, seed_b, *, salted_dims):
    # The imported dense v1.5.8 GEMM calls this adapter for Pearl V3 work.
    if salted_dims is None:
        raise ValueError("The merge miner requires salted Pearl V3 jobs")
    run_kernel(lib.bind_pearl, a, b, key, seed_a, seed_b, *salted_dims)


def reference(a, b, key, m, n, domain):
    def bind(root, dimension, axis):
        salt = blake3(f"{domain}/cert-v3/noise-seed/{axis}".encode()).digest()
        return blake3(root + struct.pack("<I", dimension) + bytes(28), key=salt).digest()

    seed_b = blake3(key + bind(b, n, "B")).digest()
    return blake3(seed_b + bind(a, m, "A")).digest(), seed_b


def check_domains():
    m, n = 2048, 8192
    a, b, key = bytes(range(32)), bytes(range(32, 64)), bytes(range(64, 96))
    tensors = [torch.tensor(list(data), device="cuda", dtype=torch.uint8) for data in (a, b, key)]
    seeds = [torch.empty(32, dtype=torch.uint8, device="cuda") for _ in range(2)]
    for domain, kernel in (("bitinference", lib.bind_bin), ("pearl", lib.bind_pearl)):
        run_kernel(kernel, *tensors, *seeds, m, n)
        actual = tuple(bytes(item.tolist()) for item in seeds)
        if actual != reference(a, b, key, m, n, domain):
            raise RuntimeError(f"GPU seed mismatch for {domain}")
        print(f"CUDA_SEED_PARITY {domain} V3", flush=True)
