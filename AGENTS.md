# Set up Bitinference mining

Start on the user's Linux x86-64 host. Read the [miner guide](https://docs.bitinference.ai/mine-bin) for the current mining paths.

1. Check `uname -sm`, `getconf GNU_LIBC_VERSION`, and `command -v curl python3 sha256sum`. The release requires glibc 2.39 or later (Ubuntu 24.04 works).
2. Run `./setup.sh --wallet-only`. On a clean host, it downloads the pinned [public release](https://github.com/Bitplanet-L1/bitinference-miner/releases/tag/v1.5.7-kit.1) and checks the published SHA-256. With no terminal, setup generates a passphrase and saves it as `passphrase.txt` in the wallet directory (mode 0600). Do not print it. To use the user's own, pass it through an inherited descriptor specified by `BIN_WALLET_PASSPHRASE_FD`. Keep it out of command arguments, shell history, and logs. If `curl`, `python3` or similar are missing, setup prints the `apt-get` line to run.
3. Check that setup prints a mainnet `bin1z…` receiving address and the paths to the wallet database and recovery phrase. Run the same command again and check that it prints the same address. The user should back up the recovery phrase offline.
4. Give the user their public address and wallet paths. Keep the wallet and recovery phrase on their host. Look up a credited transaction in the [BIN explorer](https://explorer.bitinference.ai/), using its transaction ID to check the amount, address, and confirmations.


## Check the pool without a GPU

Run `./setup.sh --pool-check`. Check for `POOL_REACHED` and `JOB_RECEIVED` and report the address. Mining shares needs a Hopper GPU, so stop there on a machine without one and say so.

## Pearl pool regtest without a GPU

Run `scripts/regtest-cpu/run.sh` on Ubuntu 24.04 x86-64 (about 10 minutes). Check that it ends with `DONE` and shows a Pearl and a BIN coinbase value.

## Verify a pool share

1. On the GPU host, run `./setup.sh --preflight`. Check the NVIDIA device list and the worker's CPU preflight output. Start with an H100 or H200, a CUDA 13-capable driver, Docker, and NVIDIA Container Toolkit.
2. Tell the user the mainnet preview verifies shares. Block submission and worker payouts are disabled. Run `./setup.sh --address "$BIN_ADDRESS" --once` using the public address from the wallet step. Stratum uses `pool.bitinference.ai:3333` with worker login `BIN_ADDRESS.gpu` and the dummy password `x`.
3. Check for `SHARE_RESULT True` in the worker output. At `https://pool.bitinference.ai/api/miner/$BIN_ADDRESS`, check that `accepted` and `auxShares` increased. `/api/payouts` returns the pool's payout status and transfer history.

For direct mining through a synced BIN node, install `zstd` and run `./load-native-image.sh`. Check that each archive part passes SHA-256 and the gateway prints its help. Use the [direct mining command](https://docs.bitinference.ai/mine-bin#mine-through-your-own-node) with the user's node configuration and receiving address.
