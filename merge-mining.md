# Merge mine Pearl and BIN

A single Pearl job can pay two coinbases. The pool puts the BIN candidate
hash into the Pearl coinbase before sending work to the miner. If the same
proof meets both network targets, the pool submits the Pearl block to
`pearld` and the parent header, certificate and coinbase Merkle proof to
`bind`. The Pearl coinbase pays the pool's `--wallet` address. The BIN
coinbase pays the BIN node's `--miningaddr` address.

## Try it on regtest with one command (no GPU)

On Ubuntu 24.04 x86-64, as root or with `sudo`, this builds Pearl at the pinned revision, starts a BIN and a Pearl regtest chain and the reference pool, mines one V4 job on the CPU with Pearl's own prover, and checks that the same proof paid a coinbase on both chains:

```bash
git clone https://github.com/Bitplanet-L1/bitinference-miner.git
cd bitinference-miner
scripts/regtest-cpu/run.sh
```

It takes about 10 minutes, nearly all of it compiling Pearl. It generates its own wallet passphrases and keeps them with the run files in `~/bin-regtest/run` (mode 0600). It ends with both payout amounts, both block hashes and a check that the two blocks carry the same proof. Nothing leaves the machine except the downloads: the BIN release and reference pool are checked against published SHA-256 sums, Pearl is fetched at its pinned commit, and Go and Rust come from their official sites.

The sections below explain each step if you want to wire the same flow into your own pool.

## Choose a compatible chain pair

| Chain pair | Parent certificate | Status |
| --- | --- | --- |
| Pearl mainnet + BIN mainnet | Dense V3, including Pearl v1.5.8 | The first accepted mainnet BIN AuxPow block was [block 3,619](https://explorer.bitinference.ai/block/ba85dd5c4bdb1663643d54721d3795126589cb10c6aef350fb2ba586a9708701). The proof missed Pearl’s network target. |
| Pearl testnet or testnet2 + public BIN testnet | V4 (FP8) at the observed Pearl tips | The deployed BIN testnet policy disables V4 parent acceptance. |
| Pearl regtest + BIN regtest | V4 from Pearl height 1, BIN AuxPow from height 21 | One GPU and one proof produced wallet-owned coinbases on both regtest chains. |

BIN mainnet activates AuxPow at height 3,118. The Pearl V3 worker uses Pearl’s salt domain. The native BIN miner uses BIN’s salt domain.

## Integrate with a running Pearl pool

1. Start a synced BIN release node with your operator’s BIN receiving address in `--miningaddr`. Keep its RPC on loopback. Mainnet bootstraps through `peer.bitinference.ai:45108`. The release wallet generates hybrid `bin1z…` addresses. Older wallets may have Taproot `bin1p…` addresses. Validate ownership in the wallet before setting the address. [BIN node release](https://github.com/Bitplanet-L1/bitinference-miner/releases/tag/v1.5.7-kit.1)
2. Keep Pearl as the primary node. Poll BIN’s `getauxblock` independently of Pearl’s `getblocktemplate`. Save `hash`, `chainid`, and `target` with each Stratum job. When a miner submits an older job, use the saved BIN candidate for that job.
3. Build Pearl’s coinbase from its real template. Include the BIP34 height, `coinbaseaux.flags`, extranonce split, the Pearl payout output, and any required witness commitment. Before locktime, add one zero-value output with script `6a28` followed by 40 bytes: ASCII `BINM`, the chain ID as a little-endian uint32, and the 32-byte BIN candidate hash in wire order. Reverse the bytes of the displayed RPC hash. Recompute the Merkle root and branches using the actual transactions.
4. Verify the submitted certificate against the committed Pearl header and the pool share target before crediting it. For V3 and V4 certificate-aware workers, `mining.submit` takes `[workerName, jobId, extraNonce2, nTime, certificateHex]`. V3 parent headers are 108 bytes after the proof commitment is included. The V4 worker also needs the Pearl ancestor header. This reference pool delivers ten notification fields. The regtest controller adds the ancestor from the matching Pearl template and adjusts Merkle sibling order for the upstream parser.
5. Compare the verified work with each network’s target and submit independently. Use Pearl `submitblock` for a Pearl winner. Serialize BIN AuxPow as the 108-byte parent header, versioned certificate, raw coinbase, little-endian uint32 branch count, sibling hashes in leaf-to-root wire order, and little-endian uint32 coinbase index (zero). Call BIN `submitauxblock [hash, auxPowHex]` with the original job’s candidate hash. After a null result, confirm the block on the active BIN chain.
6. Keep the two reward destinations separate. `--wallet` is a Pearl address. BIN’s `--miningaddr` receives the BIN coinbase. The reference adapter tracks AuxPow shares and blocks. To distribute BIN to workers, an operator must separately account for wallet ownership, share weights, maturity, reorgs, and completed payout transactions.

In an isolated rehearsal, reject a changed Merkle sibling, duplicate `BINM` commitment, changed parent difficulty, and replayed share. For the duplicate case, rebuild the Merkle root and proof against the coinbase containing both commitments. Check that a late share keeps its original candidate when a newer one arrives.

## 1. Prepare regtest wallets and nodes

Use the published Linux BIN release (`bind`, `binctl`, `binwallet`) and Pearl’s public V4 node at revision `adbfbbac351311859f7f662060f40ef6e57fe109` (`pearld`, `prlctl`, `oyster`). Put those tools on your PATH. Extract the [reference pool adapter](https://github.com/Bitplanet-L1/bitinference-miner/releases/download/pool-reference-r2/pool-reference.tar.gz) into an empty directory and run the examples there. Check its SHA-256 against [the adapter checksum](https://github.com/Bitplanet-L1/bitinference-miner/releases/download/pool-reference-r2/pool-reference.SHA256SUMS). The adapter needs Node.js 18 or later (Ubuntu's `nodejs` package works). You will also need `jq` and `openssl`. [Pearl V4 node and build instructions](https://github.com/pearl-research-labs/pearl/tree/adbfbbac351311859f7f662060f40ef6e57fe109)

```bash
umask 077
run_dir=$(mktemp -d)
rpc_user=dual-probe
bin_node=$(type -P bind)
pearl_pass=$(openssl rand -hex 24)
bin_pass=$(openssl rand -hex 24)
touch "$run_dir/empty.conf"

oyster --configfile="$run_dir/empty.conf" --appdata="$run_dir/oyster" --regtest --create
binwallet --configfile="$run_dir/empty.conf" --appdata="$run_dir/binwallet" --regtest --create

oyster --configfile="$run_dir/empty.conf" --appdata="$run_dir/oyster" --regtest \
  --rpclisten=127.0.0.1:28553 --rpcconnect=127.0.0.1:28551 \
  --noclienttls --noservertls -u "$rpc_user" -P "$pearl_pass" &
oyster_pid=$!

binwallet --configfile="$run_dir/empty.conf" --appdata="$run_dir/binwallet" --regtest \
  --rpclisten=127.0.0.1:28573 --rpcconnect=127.0.0.1:28572 \
  --noclienttls --noservertls -u "$rpc_user" -P "$bin_pass" &
binwallet_pid=$!

pearl_wallet() {
  prlctl --configfile="$run_dir/empty.conf" --regtest --wallet --notls \
    -s 127.0.0.1:28553 -u "$rpc_user" -P "$pearl_pass" "$@"
}
bin_wallet() {
  binctl --configfile="$run_dir/empty.conf" --regtest --wallet --notls \
    -s 127.0.0.1:28573 -u "$rpc_user" -P "$bin_pass" "$@"
}

pearld --configfile="$run_dir/empty.conf" --regtest \
  --datadir="$run_dir/pearl-node" --logdir="$run_dir/pearl-logs" \
  --rpclisten=127.0.0.1:28551 --rpcuser="$rpc_user" --rpcpass="$pearl_pass" \
  --nolisten --nodnsseed --notls &
pearl_pid=$!

start_bin() {
  "$bin_node" --configfile="$run_dir/empty.conf" --regtest \
    --datadir="$run_dir/bin-node" --logdir="$run_dir/bin-logs" \
    --rpclisten=127.0.0.1:28572 --rpcuser="$rpc_user" --rpcpass="$bin_pass" \
    --nolisten --nodnsseed --notls "$@" &
  bin_pid=$!
}

pearl() {
  prlctl --configfile="$run_dir/empty.conf" --regtest --notls \
    -s 127.0.0.1:28551 -u "$rpc_user" -P "$pearl_pass" "$@"
}
bin() {
  binctl --configfile="$run_dir/empty.conf" --regtest --notls \
    -s 127.0.0.1:28572 -u "$rpc_user" -P "$bin_pass" "$@"
}

start_bin
```

Once both wallets have connected to their nodes, create and record the
payout addresses. Unlock the BIN wallet briefly so it can derive the
post-quantum keys for its mining address. Restart the BIN node with that
address.

```bash
pearl_addr=$(pearl_wallet getnewaddress)
read -rs -p 'BIN wallet passphrase: ' bin_wallet_pass
printf '\n'
bin_wallet walletpassphrase "$bin_wallet_pass" 60
unset bin_wallet_pass
bin_addr=$(bin_wallet getnewaddress)
bin_wallet walletlock
printf 'Pearl %s\nBIN %s\n' "$pearl_addr" "$bin_addr"
pearl_wallet validateaddress "$pearl_addr" | jq -e '.ismine == true'
bin_wallet validateaddress "$bin_addr" | jq -e '.ismine == true'

kill "$bin_pid"
wait "$bin_pid"
start_bin --miningaddr="$bin_addr"

# Run once BIN node RPC is ready again.
pearl getblockchaininfo | jq -e '.chain == "regtest" and .blocks == 0'
bin getblockchaininfo | jq -e '.chain == "regtest" and .blocks == 0'
bin generate 20
bin getauxblock | jq '{hash, chainid, bits, target}'
pearl getblocktemplate '{"rules":["segwit"]}' |
  jq '{height, requiredcertversion, bits, previousblockhash}'
```

Expect BIN's next height to be 21 and Pearl's template to report height 1
and `requiredcertversion: 4`. On the pinned regtest pair, the compact targets
are both `1e010000`. The `generate 20` blocks also pay the BIN address. Use the
identified AuxPow block at height 21 for the dual-payout check.

## 2. Start the pool

```bash
BINPOOL_BIND_HOST=127.0.0.1 \
BINPOOL_RPC_USER="$rpc_user" BINPOOL_RPC_PASSWORD="$pearl_pass" \
BINPOOL_AUX_RPC_USER="$rpc_user" BINPOOL_AUX_RPC_PASSWORD="$bin_pass" \
node src/pool.js --wallet "$pearl_addr" --port 3333 --api-port 8080 \
  --rpc-url http://127.0.0.1:28551 --aux-rpc-url http://127.0.0.1:28572 \
  --data-dir "$run_dir/pool" --no-bootstrap &
pool_pid=$!
```

Keep Stratum, both node RPC ports, both wallet RPC ports and the pool's
HTTP API on loopback. The controller uses the Stratum port locally and
sends only the job to the GPU. The pool calls BIN's `verifyauxshare` RPC
before crediting a V4 share.

## 3. Mine one V4 job

Build the upstream Pearl FP8 miner dependencies on the controller and
GPU host. On a machine without a GPU, `scripts/regtest-cpu/run.sh` runs this step with Pearl's CPU prover. Otherwise use one Hopper or Blackwell GPU with a CUDA 13-capable driver
and the `libatomic` runtime. The worker uses a synthetic matrix workload.
The controller builds the V4 certificate on the CPU after it gets the
winning opening. [Pearl FP8 miner source](https://github.com/pearl-research-labs/pearl/tree/9785d90bd4d98a52b804d4438328bff6d6ebfc1d/miner)

```bash
pool_checkout=$PWD
pearl_checkout="$run_dir/pearl-source"
git clone https://github.com/pearl-research-labs/pearl.git "$pearl_checkout"
git -C "$pearl_checkout" checkout --detach 9785d90bd4d98a52b804d4438328bff6d6ebfc1d
(
  cd "$pearl_checkout"
  RUSTC_BOOTSTRAP=1 uv sync --package vllm-miner --no-dev --no-editable --locked
)
export pearl_checkout pool_checkout

pearl getblocktemplate '{"rules":["segwit"]}' > "$run_dir/pearl-template.json"
bin getauxblock > "$run_dir/bin-candidate.json"

# Use this command when the controller has the GPU.
"$pearl_checkout/.venv/bin/python" scripts/regtest-dual-payout/submit.py \
  "$pearl_addr" "$run_dir" bash -c '
    CUDA_VISIBLE_DEVICES=0 PYTHONPATH="$pearl_checkout/miner/pearl-gemm" \
      "$pearl_checkout/.venv/bin/python" "$pool_checkout/scripts/regtest-dual-payout/mine.py" \
      "$1/job.json" > "$1/hit.json"
  ' bash
```

For a separate GPU host, install the same Pearl checkout, copy
`mine.py` there and export `GPU_HOST` as the SSH hostname. With Pearl
under `~/pearl-source` and the script at `~/mine.py`, use the same
`submit.py` command and replace the `bash -c` body with the following.

```bash
ssh -o BatchMode=yes "$GPU_HOST" '
  CUDA_VISIBLE_DEVICES=0 PYTHONPATH="$HOME/pearl-source/miner/pearl-gemm" \
    "$HOME/pearl-source/.venv/bin/python" "$HOME/mine.py"
' < "$1/job.json" > "$1/hit.json"
```

The controller reconstructs the coinbase using the assigned extranonce,
checks the BIN candidate commitment, and supplies the Pearl ancestor
header from the local template. It converts the pool's Merkle siblings
to the order expected by the upstream parser. The fifth
`mining.submit` parameter is the complete V4 certificate. Expect
`Stratum result True` and then check both node tips.

For a paid run, set an independent deletion deadline from the full
hourly rate and available budget. Delete the GPU pod as soon as its
winning opening arrives and verify its absence through the provider API.
Record the allocation minutes and the billed amount.

## 4. Verify both coinbase outputs and the shared proof

Read both block hashes from the same share's submission record. For each
block, fetch the header, decoded transactions and raw block. Verify
active-chain membership and look up the UTXO paying the recorded address.

```bash
capture_block() {
  local cli=$1 hash=$2 addr=$3 out=$4 height txid vout
  "$cli" getblockheader "$hash" true > "$out.header.json"
  height=$(jq -er '.height' "$out.header.json")
  test "$("$cli" getblockhash "$height")" = "$hash" || return 1
  "$cli" getblock "$hash" 2 > "$out.block.json"
  "$cli" getblock "$hash" 0 > "$out.block.hex"
  txid=$(jq -er '.rawtx[0] | select(.vin[0].coinbase != null) | .txid' "$out.block.json")
  vout=$(jq -er --arg addr "$addr" '
    [.rawtx[0].vout[] | select(.scriptPubKey.address == $addr or
      ((.scriptPubKey.addresses // []) | index($addr) != null))]
    | select(length == 1) | .[0].n
  ' "$out.block.json")
  "$cli" gettxout "$txid" "$vout" false > "$out.utxo.json"
  jq -e '.coinbase == true and .confirmations > 0 and .value > 0' "$out.utxo.json"
  printf '%s height=%s block=%s coinbase=%s vout=%s\n' "$cli" "$height" "$hash" "$txid" "$vout"
}

pearl_hash=$(jq -er .pearl_hash "$run_dir/submission.json")
bin_hash=$(jq -er .bin_hash "$run_dir/submission.json")
capture_block pearl "$pearl_hash" "$pearl_addr" "$run_dir/pearl"
capture_block bin "$bin_hash" "$bin_addr" "$run_dir/bin"
pearl getblockheader "$pearl_hash" false > "$run_dir/pearl.header.hex"
pearl_wallet gettransaction "$(jq -r '.rawtx[0].txid' "$run_dir/pearl.block.json")"
bin_wallet gettransaction "$(jq -r '.rawtx[0].txid' "$run_dir/bin.block.json")"
```

Wallets may need to finish scanning before `gettransaction` returns the
credit. Unlock the BIN regtest wallet while it finishes deriving the
hybrid addresses if recovery stalls. The output appears before it becomes
spendable under each chain's coinbase maturity rule.

If BIN's wallet reports the transaction with zero amount, check
`bin_wallet validateaddress "$bin_addr"` for `ismine: true` and match
that address to the node's coinbase output and `gettxout` result. In the recorded run, a signature from the BIN wallet key independently matched the coinbase output’s script commitment.

The recorded V4 rehearsal produced Pearl block
`37b31aae69d2a500333c735fc535e77c43c21194b0ad569ec191cb00f99f3d30`
and BIN block `9b76bb9f253ee5309b45874e8102ed63170f5e4dcf4ce8f33bcbd95a614a8705`.
The identical 61,467-byte parent certificate had SHA-256
`8037197ac7251811f7b905f0da0d6e64f6d77321776c5ab1554ce346e0981f8f`.
The BIN proof carried the same Pearl header, a valid inclusion path for its
coinbase, and a commitment matching the BIN block hash. The wallet-owned
outputs held 3,229.64134063 PRL and 2,906.67720657 BIN on regtest.

Keep the submission record, both UTXO RPC results, both wallet addresses and
the GPU spend and deletion record together. Stop the local processes
using the PIDs recorded during setup.

```bash
kill "$pool_pid" "$oyster_pid" "$binwallet_pid" "$pearl_pid" "$bin_pid"
wait "$pool_pid" "$oyster_pid" "$binwallet_pid" "$pearl_pid" "$bin_pid"
```
