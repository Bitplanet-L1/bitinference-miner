# Bitinference miner

Bitinference rewards GPU work in BIN. A BIN wallet gives you an address where you can receive it. You can create the wallet on a CPU before you set up your GPU.

## Get a BIN address

On Linux x86-64 with glibc 2.39 or later, such as Ubuntu 24.04:

```bash
git clone https://github.com/Bitplanet-L1/bitinference-miner.git
cd bitinference-miner
./setup.sh --wallet-only
```

In a terminal it asks you to choose a wallet passphrase. With no terminal (an agent or a script) it generates one and saves it next to the wallet, readable only by you. The script checks the download and shows your BIN receiving address and the paths where it saved your wallet and 12-word recovery phrase. The same command reuses your address on later runs. Back up the recovery phrase offline.

- [Download the Linux wallet and node](https://github.com/Bitplanet-L1/bitinference-miner/releases/tag/v1.5.7-kit.1)
- [Read the mining instructions](https://docs.bitinference.ai/mine-bin)
- [Look up BIN blocks and payments](https://explorer.bitinference.ai/)


## Check the pool from a machine without a GPU

```bash
./setup.sh --pool-check
```

This creates or reuses your wallet, logs in to `pool.bitinference.ai:3333` with your address and prints `POOL_REACHED` and `JOB_RECEIVED`. It needs only `curl`, `python3` and the other tools the wallet step lists. On a fresh Ubuntu 24.04, setup prints the one `apt-get` line you need if anything is missing.

## Try the mainnet share preview

Use an NVIDIA H100 or H200 with a CUDA 13-capable driver, Docker, and NVIDIA Container Toolkit. Run the following from the starter checkout.

```bash
./setup.sh --once
```

The setup checks the GPU, creates or reuses your wallet, and connects one worker to `stratum+tcp://pool.bitinference.ai:3333`. It stops when the pool verifies a share and prints the address lookup and payout history URLs. Use `--address` with an existing BIN address, especially on a rented GPU. Copy only the public address to that host.

The public preview records verified work. Block submission and worker payouts are disabled during the preview. See the [mining guide](https://docs.bitinference.ai/mine-bin) and the [Pearl pool operator guide](merge-mining.md). Pool operators can run the whole Pearl + BIN regtest flow on a CPU-only machine with `scripts/regtest-cpu/run.sh`.

## Mine through your own BIN node

The native vLLM image gets jobs from a BIN node over local RPC. Load the prebuilt Linux x86-64 image with Docker and `zstd` installed.

```bash
./load-native-image.sh
```

The script downloads the [native miner release](https://github.com/Bitplanet-L1/bitinference-miner/releases/tag/native-ecaa70a.1), verifies each part, and runs the gateway help command on CPU. Follow the [node instructions](https://docs.bitinference.ai/run-a-node) and the [direct mining command](https://docs.bitinference.ai/mine-bin#mine-through-your-own-node) to run it on your GPU.
