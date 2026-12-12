#!/usr/bin/env bash
# One command: Pearl + BIN regtest merge mining on a machine with no GPU.
# One CPU-mined Pearl V4 proof earns a coinbase on both chains; the script then
# checks both payouts. Ubuntu 24.04 x86-64, run as root or with sudo available.
# Takes about 10 minutes, almost all of it building Pearl from source.
#   usage: scripts/regtest-cpu/run.sh [work-dir]
set -euo pipefail
umask 077

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
work=$(realpath -m -- "${1:-${BIN_REGTEST_DIR:-$HOME/bin-regtest}}")
pearl_rev=adbfbbac351311859f7f662060f40ef6e57fe109
kit=https://github.com/Bitplanet-L1/bitinference-miner/releases/download
bin_archive=bitinference-linux-amd64.tar.gz
bin_sha=7ad0a29c0e926ca8031ee986ff93c5ff386daa4e5a5d721af19b0366b6431ec4
pool_sha=1abac61970c83cc85819db7db8d0e6f2352c300dd460cf54fe5d65e7e5486b6a

[[ $(uname -sm) == 'Linux x86_64' ]] || { echo 'Use a Linux x86-64 host (Ubuntu 24.04).' >&2; exit 1; }
sudo=''; [[ $EUID -eq 0 ]] || sudo=sudo
step() { printf '\n== %s\n' "$*"; }

step 'Install system packages'
$sudo apt-get update -qq
$sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
  ca-certificates curl git jq openssl python3 nodejs build-essential clang libclang-dev \
  pkg-config libssl-dev cmake bsdutils >/dev/null

mkdir -p "$work/run" "$work/dl"; cd "$work"
export PATH="$work/tools/bin:$work/go/bin:$HOME/.cargo/bin:$PATH"

step 'Download BIN release and reference pool (SHA-256 verified) and Pearl source (pinned commit)'
(
  cd dl
  [[ -s $bin_archive ]] || curl -fsSLO "$kit/v1.5.7-kit.1/$bin_archive"
  [[ -s pool-reference.tar.gz ]] || curl -fsSLO "$kit/pool-reference-r2/pool-reference.tar.gz"
  [[ -s pearl-src.tar.gz ]] || curl -fsSL -o pearl-src.tar.gz \
    "https://codeload.github.com/pearl-research-labs/pearl/tar.gz/$pearl_rev"
  printf '%s  %s\n%s  %s\n' "$bin_sha" "$bin_archive" "$pool_sha" pool-reference.tar.gz | sha256sum -c -
)
mkdir -p tools/bin pool pearl
tar xzf "dl/$bin_archive" -C tools/bin ./bind ./binwallet ./binctl
tar xzf dl/pool-reference.tar.gz -C pool
[[ -d pearl/node ]] || tar xzf dl/pearl-src.tar.gz --strip-components=1 -C pearl

if [[ ! -x tools/bin/pearld || ! -x tools/bin/prlctl || ! -x tools/bin/oyster || ! -x tools/bin/cpu-worker ]]; then
  step 'Install Go and Rust'
  [[ -x go/bin/go ]] || {
    gover=$(curl -fsSL 'https://go.dev/dl/?mode=json' | jq -r '.[0].version')
    curl -fsSL "https://go.dev/dl/$gover.linux-amd64.tar.gz" | tar xz -C "$work"
  }
  command -v cargo >/dev/null || curl -fsSL https://sh.rustup.rs | sh -s -- -y --profile minimal >/dev/null
  step 'Build Pearl at the pinned revision (the slow part, about 6 minutes)'
  export RUSTC_BOOTSTRAP=1 CGO_LDFLAGS_ALLOW='.*zk_pow_ffi.*'
  (
    cd pearl
    (make -C xmss CC=gcc CXX=g++ && go mod download) >"$work/run/go-prep.log" 2>&1 &
    prep_pid=$!
    (cd zk-pow && cargo run --release --no-default-features --bin build_cache \
        src/v4/api/v4_cache.bin src/v2/circuit/v2_cache.bin src/v1/v1_cache.bin
     cd bindings/go && cargo build --release) >"$work/run/rust.log" 2>&1
    wait "$prep_pid" || { tail -20 "$work/run/go-prep.log" >&2; exit 1; }
    go build -tags xmss,zkpow -o "$work/tools/bin/pearld" ./node
    go build -tags xmss,zkpow -o "$work/tools/bin/prlctl" ./node/cmd/prlctl
    go build -tags xmss,zkpow -o "$work/tools/bin/oyster" ./wallet
    go build -tags xmss,zkpow -o "$work/tools/bin/cpu-worker" "$here/worker.go"
  )
fi

step 'Start both regtest chains'
run_dir="$work/run"
# A rerun starts from fresh chains and wallets. Keep the old ones (and their passphrases) aside.
if compgen -G "$run_dir/binwallet*" >/dev/null; then
  old="$work/run.prev-$(date +%s)"; mkdir -p "$old"
  for f in binwallet oyster bin-node pearl-node pool bin-logs pearl-logs; do [[ -e $run_dir/$f ]] && mv "$run_dir/$f" "$old/"; done
  mv "$run_dir"/*.pass "$old/" 2>/dev/null || true
fi
touch "$run_dir/empty.conf"
rpc_user=dual-probe
pearl_pass=$(openssl rand -hex 24); bin_pass=$(openssl rand -hex 24)
pids=()
cleanup() { kill "${pids[@]}" 2>/dev/null || true; }
trap cleanup EXIT

create_wallet() {  # name executable: random passphrase kept in $run_dir/NAME.pass
  openssl rand -hex 24 >"$run_dir/$1.pass"
  { sleep 1; cat "$run_dir/$1.pass"; sleep .5; cat "$run_dir/$1.pass"; sleep .5; printf 'n\nn\nOK\n'; } |
    timeout 120 script -eqc "$2 --configfile=$run_dir/empty.conf --appdata=$run_dir/$1 --regtest --create" \
      /dev/null >"$run_dir/create-$1.log"
}
wait_for() { for _ in $(seq 1 90); do "$@" >/dev/null 2>&1 && return 0; sleep 2; done; echo "Timed out: $*" >&2; return 1; }

pearl_wallet() { prlctl --configfile="$run_dir/empty.conf" --regtest --wallet --notls -s 127.0.0.1:28553 -u "$rpc_user" -P "$pearl_pass" "$@"; }
bin_wallet()   { binctl --configfile="$run_dir/empty.conf" --regtest --wallet --notls -s 127.0.0.1:28573 -u "$rpc_user" -P "$bin_pass" "$@"; }
pearl() { prlctl --configfile="$run_dir/empty.conf" --regtest --notls -s 127.0.0.1:28551 -u "$rpc_user" -P "$pearl_pass" "$@"; }
bin()   { binctl --configfile="$run_dir/empty.conf" --regtest --notls -s 127.0.0.1:28572 -u "$rpc_user" -P "$bin_pass" "$@"; }
bin_node=$(type -P bind)  # `bind` alone is a bash builtin
start_bin() {
  "$bin_node" --configfile="$run_dir/empty.conf" --regtest --datadir="$run_dir/bin-node" --logdir="$run_dir/bin-logs" \
    --rpclisten=127.0.0.1:28572 --rpcuser="$rpc_user" --rpcpass="$bin_pass" --nolisten --nodnsseed --notls "$@" \
    >"$run_dir/bin-node.log" 2>&1 &
  bin_pid=$!; pids+=("$bin_pid")
}

create_wallet binwallet binwallet
create_wallet oyster oyster
binwallet --configfile="$run_dir/empty.conf" --appdata="$run_dir/binwallet" --regtest --rpclisten=127.0.0.1:28573 \
  --rpcconnect=127.0.0.1:28572 --noclienttls --noservertls -u "$rpc_user" -P "$bin_pass" >"$run_dir/binwallet.log" 2>&1 &
pids+=($!)
start_bin
wait_for bin getblockchaininfo

bin_addr=''
for _ in $(seq 1 60); do  # the wallet needs a moment to connect to its node
  bin_wallet walletpassphrase "$(cat "$run_dir/binwallet.pass")" 900 >/dev/null 2>&1 || true
  if out=$(bin_wallet getnewaddress 2>/dev/null) && [[ $out == rbin1* ]] &&
     bin_wallet validateaddress "$out" 2>/dev/null | jq -e '.ismine == true' >/dev/null 2>&1; then bin_addr=$out; break; fi
  sleep 2
done
[[ -n $bin_addr ]] || { echo 'The BIN wallet did not come up.' >&2; exit 1; }
kill "$bin_pid"; wait "$bin_pid" 2>/dev/null || true
start_bin --miningaddr="$bin_addr"
wait_for bin getblockchaininfo
bin getblockchaininfo | jq -e '.chain == "regtest" and .blocks == 0' >/dev/null
bin generate 20 >/dev/null

oyster --configfile="$run_dir/empty.conf" --appdata="$run_dir/oyster" --regtest --rpclisten=127.0.0.1:28553 \
  --rpcconnect=127.0.0.1:28551 --noclienttls --noservertls -u "$rpc_user" -P "$pearl_pass" >"$run_dir/oyster.log" 2>&1 &
pids+=($!)
pearld --configfile="$run_dir/empty.conf" --regtest --datadir="$run_dir/pearl-node" --logdir="$run_dir/pearl-logs" \
  --rpclisten=127.0.0.1:28551 --rpcuser="$rpc_user" --rpcpass="$pearl_pass" --nolisten --nodnsseed --notls \
  >"$run_dir/pearld.log" 2>&1 &
pids+=($!)
wait_for pearl getblockchaininfo
pearl_addr=''
for _ in $(seq 1 60); do
  if out=$(pearl_wallet getnewaddress 2>/dev/null) && [[ $out == rprl1* ]] &&
     pearl_wallet validateaddress "$out" 2>/dev/null | jq -e '.ismine == true' >/dev/null 2>&1; then pearl_addr=$out; break; fi
  sleep 2
done
[[ -n $pearl_addr ]] || { echo 'The Pearl wallet did not come up.' >&2; exit 1; }
pearl getblockchaininfo | jq -e '.chain == "regtest" and .blocks == 0' >/dev/null
pearl getblocktemplate '{"rules":["segwit"]}' >"$run_dir/pearl-template.json"
jq -e '.height == 1 and .requiredcertversion == 4' "$run_dir/pearl-template.json" >/dev/null
bin getauxblock >"$run_dir/bin-candidate.json"
printf 'Pearl payout address: %s\nBIN payout address:   %s\n' "$pearl_addr" "$bin_addr"

step 'Start the reference pool'
(
  cd pool
  BINPOOL_BIND_HOST=127.0.0.1 BINPOOL_RPC_USER="$rpc_user" BINPOOL_RPC_PASSWORD="$pearl_pass" \
  BINPOOL_AUX_RPC_USER="$rpc_user" BINPOOL_AUX_RPC_PASSWORD="$bin_pass" \
  exec node src/pool.js --wallet "$pearl_addr" --port 3333 --api-port 8080 \
    --rpc-url http://127.0.0.1:28551 --aux-rpc-url http://127.0.0.1:28572 \
    --data-dir "$run_dir/pool" --no-bootstrap >"$run_dir/pool.log" 2>&1
) &
pids+=($!)
wait_for bash -c 'exec 3<>/dev/tcp/127.0.0.1/3333'

step 'Mine one V4 job on the CPU and submit it'
python3 -I "$here/submit_cpu.py" "$pearl_addr" "$run_dir" "$work/tools/bin/cpu-worker"

step 'Verify both coinbase payouts and the shared proof'
capture_block() {
  local cli=$1 hash=$2 addr=$3 out=$4 height txid vout
  "$cli" getblockheader "$hash" true >"$out.header.json"
  height=$(jq -er '.height' "$out.header.json")
  [[ $("$cli" getblockhash "$height") == "$hash" ]]
  "$cli" getblock "$hash" 2 >"$out.block.json"
  "$cli" getblock "$hash" 0 >"$out.block.hex"
  txid=$(jq -er '.rawtx[0] | select(.vin[0].coinbase != null) | .txid' "$out.block.json")
  vout=$(jq -er --arg addr "$addr" '[.rawtx[0].vout[] | select(.scriptPubKey.address == $addr or
    ((.scriptPubKey.addresses // []) | index($addr) != null))] | select(length == 1) | .[0].n' "$out.block.json")
  "$cli" gettxout "$txid" "$vout" false >"$out.utxo.json"
  jq -e '.coinbase == true and .confirmations > 0 and .value > 0' "$out.utxo.json" >/dev/null
  printf '%-5s height=%s value=%s block=%s\n' "$cli" "$height" "$(jq -r .value "$out.utxo.json")" "$hash"
}
pearl_hash=$(jq -er .pearl_hash "$run_dir/submission.json")
bin_hash=$(jq -er .bin_hash "$run_dir/submission.json")
wait_for pearl getblockheader "$pearl_hash"  # the pool submits both blocks right after accepting the share
wait_for bin getblockheader "$bin_hash"
capture_block pearl "$pearl_hash" "$pearl_addr" "$run_dir/pearl"
capture_block bin "$bin_hash" "$bin_addr" "$run_dir/bin"
python3 -I - "$run_dir" <<'PY'
import hashlib, json, pathlib, struct, sys
d = pathlib.Path(sys.argv[1])
sha = lambda b: hashlib.sha256(b).digest()
dbl = lambda b: sha(sha(b))
sub = json.loads((d / "submission.json").read_text())
cert = bytes.fromhex((d / "certificate.hex").read_text())
tx = bytes.fromhex(sub["unsigned_coinbase"])
pearl_block = bytes.fromhex((d / "pearl.block.hex").read_text())
bin_block = bytes.fromhex((d / "bin.block.hex").read_text())
header = bytes.fromhex(sub["parent_header"])
assert len(header) == 108 and cert[:4] == struct.pack("<I", 4) and cert[4:36] == dbl(header)
assert pearl_block.startswith(cert + header), "Pearl block does not carry the shared proof"
siblings = [bytes.fromhex(x) for x in sub["notify"][4]]
root = dbl(tx)
for sibling in siblings:
    root = dbl(root + sibling)
assert root == header[36:68], "coinbase proof does not reach the Pearl Merkle root"
assert header + cert + tx in bin_block, "BIN block does not carry the same Pearl header, proof and coinbase"
print(f"Same {len(cert):,}-byte V4 proof is in both blocks (sha256 {sha(cert).hex()[:16]}...).")
PY
bin_wallet walletlock >/dev/null 2>&1 || true
printf '\nDONE: one CPU-mined Pearl proof paid a coinbase on Pearl and on BIN (regtest). Files: %s\n' "$run_dir"
