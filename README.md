# Bitinference miner

Bitinference rewards GPU work in BIN. A BIN wallet gives you an address where you can receive it. You can create the wallet on a CPU before you set up your GPU.

## Get a BIN address

On Linux x86-64 with glibc 2.39 or later, such as Ubuntu 24.04:

```bash
git clone https://github.com/Bitplanet-L1/bitinference-miner.git
cd bitinference-miner
./setup.sh --wallet-only
```

Choose a wallet passphrase when prompted. The script checks the download and shows your BIN receiving address and the paths where it saved your wallet and 12-word recovery phrase. The same command reuses your address on later runs. Back up the recovery phrase offline.

- [Download the Linux wallet and node](https://github.com/Bitplanet-L1/bitinference-miner/releases/tag/v1.5.7-kit.1)
- [Read the mining instructions](https://docs.bitinference.ai/mine-bin)
- [Look up BIN blocks and payments](https://explorer.bitinference.ai/)
