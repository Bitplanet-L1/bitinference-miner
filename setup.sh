#!/usr/bin/env bash
set -euo pipefail
umask 077

release=v1.5.7-kit.1
archive=bitinference-linux-amd64.tar.gz
checksum=7ad0a29c0e926ca8031ee986ff93c5ff386daa4e5a5d721af19b0366b6431ec4
downloads="https://github.com/Bitplanet-L1/bitinference-miner/releases/download/$release"
pool_image=ghcr.io/pearl-research-labs/pearl/vllm-miner@sha256:5754fda7d4bd4a589ebf70cd63a21193646fe2692119574ea2829c6c8193b220
worker_archive=pool-worker-runtime.tar.gz
worker_checksum=f39e01e09d0135c0a0045274771007cbb8383f377625f7fee42684f0d32e1f5c
pool=stratum+tcp://pool.bitinference.ai:3333
pool_api=https://pool.bitinference.ai
root="${XDG_DATA_HOME:-$HOME/.local/share}/bitinference-miner"
script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  cat <<'EOF'
Usage: ./setup.sh [--wallet-only | --pool-check | --preflight | --address BIN_ADDRESS] [--once]

Start one GPU worker on the Bitinference mainnet share preview. The preview
verifies shares. Block submission and worker payouts are disabled.

--wallet-only       Create or read your local wallet without Docker or a GPU.
--pool-check        Create or read your wallet, then log in to the pool and receive
                    one job. Needs no GPU or Docker.
--preflight         Check the driver, GPU, Docker and the miner image.
--address ADDRESS   Use an address from a wallet you already control.
--once              Stop after the first accepted share.

The first wallet setup prompts for a passphrase. With no terminal (an agent or a
script) it generates one and saves it next to the wallet, mode 0600. To choose your
own, pass a single line through an inherited descriptor specified by
BIN_WALLET_PASSPHRASE_FD.
EOF
}

mode=mine
address=''
once=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --wallet-only) mode=wallet ;;
    --pool-check) mode=poolcheck ;;
    --preflight) mode=preflight ;;
    --once) once+=(--once) ;;
    --address)
      [[ $# -gt 1 ]] || { usage >&2; exit 2; }
      address=$2
      shift
      ;;
    *) usage >&2; exit 2 ;;
  esac
  shift
done

[[ $(uname -s) == Linux && $(uname -m) == x86_64 ]] || {
  printf '%s\n' 'Use a Linux x86-64 host (Ubuntu 24.04 or compatible glibc 2.39+).' >&2
  exit 1
}
if [[ "$mode" == mine || "$mode" == preflight ]]; then
  for command in nvidia-smi docker; do
    command -v "$command" >/dev/null || { printf 'Missing %s\n' "$command" >&2; exit 1; }
  done
  driver_info=$(LC_ALL=C nvidia-smi)
  if ! [[ "$driver_info" =~ CUDA[[:space:]]Version:[[:space:]]+([0-9]+)\. ]] ||
    (( BASH_REMATCH[1] < 13 )); then
    printf '%s\n' 'Use an NVIDIA driver that supports CUDA 13.' >&2
    exit 1
  fi
  gpu=$(nvidia-smi --query-gpu=index,compute_cap --format=csv,noheader |
    awk -F ', ' '$2 == "9.0" && !found++ { print $1 }')
  [[ "$gpu" =~ ^[0-9]+$ ]] || { printf '%s\n' 'The pool worker needs a Hopper GPU (H100 or H200).' >&2; exit 1; }
  docker info --format '{{.ServerVersion}}' >/dev/null
  docker pull --platform linux/amd64 "$pool_image"
  docker run --rm --gpus "device=$gpu" --entrypoint nvidia-smi "$pool_image" -L
  worker_dir=$(mktemp -d)
  trap 'rm -rf -- "$worker_dir" "${scratch:-$worker_dir}"' EXIT
  curl -q --fail --silent --show-error --location --retry 2 --proto '=https' --max-time 90 \
    --output "$worker_dir/$worker_archive" "$downloads/$worker_archive"
  printf '%s  %s\n' "$worker_checksum" "$worker_archive" | (cd "$worker_dir" && sha256sum -c -)
  tar -xzf "$worker_dir/$worker_archive" -C "$worker_dir"
  worker_container=(docker run --rm --init --mount "type=bind,src=$worker_dir,dst=/opt/pool-worker,readonly"
    --env PYTHONPATH=/opt/pool-worker/py --env PYTHONUNBUFFERED=1
    --entrypoint /usr/local/venv/bin/python)
  "${worker_container[@]}" --network none "$pool_image" /opt/pool-worker/run_worker.py --preflight
  [[ "$mode" != preflight ]] || exit 0
fi

if [[ -n "$address" ]]; then
  [[ ( "$mode" == mine || "$mode" == poolcheck ) && "$address" =~ ^bin1[pz][a-z0-9]{58}$ ]] ||
    { printf '%s\n' 'Supply a mainnet BIN receiving address, in mining or --pool-check mode.' >&2; exit 2; }
else
  missing=()
  for command in curl sha256sum tar python3 getconf flock; do
    command -v "$command" >/dev/null || missing+=("$command")
  done
  if (( ${#missing[@]} )); then
    printf 'Missing: %s\n' "${missing[*]}" >&2
    printf '%s\n' 'On Ubuntu or Debian, install them with:' \
      '  sudo apt-get update && sudo apt-get install -y curl ca-certificates python3 coreutils util-linux tar' >&2
    exit 1
  fi
  glibc=$(getconf GNU_LIBC_VERSION 2>/dev/null || :)
  if [[ "$glibc" != 'glibc '* ]] || [[ $(printf '%s\n' 2.39 "${glibc#glibc }" | sort -V | head -1) != 2.39 ]]; then
    printf '%s\n' 'This release needs glibc 2.39 or newer (for example, Ubuntu 24.04).' >&2
    exit 1
  fi

  mkdir -p -- "$root"
  if [[ ! -O "$root" ]] || [[ $(stat -c '%a' "$root") != 700 ]]; then
    printf 'Make %s a directory you own with mode 0700.\n' "$root" >&2
    exit 1
  fi
  bin="$root/$release"
  exec 9>"$root/.install.lock"
  flock 9
  if [[ ! -x "$bin/binwallet" ]]; then
    scratch=$(mktemp -d "$root/download.XXXXXXXX")
    trap 'rm -rf -- "$scratch" "${worker_dir:-$scratch}"' EXIT
    curl -q --fail --silent --show-error --location --retry 2 --proto '=https' --max-time 300 \
      --output "$scratch/$archive" "$downloads/$archive"
    curl -q --fail --silent --show-error --location --retry 2 --proto '=https' --max-time 60 \
      --output "$scratch/SHA256SUMS" "$downloads/SHA256SUMS"
    [[ $(cat "$scratch/SHA256SUMS") == "$checksum  $archive" ]] || {
      printf '%s\n' 'The published checksum does not match this setup version.' >&2
      exit 1
    }
    (cd "$scratch" && sha256sum -c SHA256SUMS)
    mkdir -- "$scratch/bin"
    tar -xzf "$scratch/$archive" -C "$scratch/bin"
    mv -T -- "$scratch/bin" "$bin"
  fi
  flock -u 9
  exec 9>&-

  address=$(python3 "$script_dir/wallet-address.py" "$bin/binwallet" "$root")
  printf 'BIN address: %s\nWallet database: %s\nRecovery phrase: %s\n' \
    "$address" "$root/wallet/mainnet/wallet.db" "$root/wallet/recovery-phrase.txt"
  printf 'Copy the recovery phrase to an offline backup. Keep it and your passphrase private.\n'
  printf 'Explorer: https://explorer.bitinference.ai/address/%s\n' "$address"
fi

if [[ "$mode" == poolcheck ]]; then
  python3 "$script_dir/pool-worker/pool_check.py" --address "$address"
fi

if [[ "$mode" == mine ]]; then
  printf '%s\n' 'Mainnet share preview. Block submission and payouts are disabled.'
  printf 'Stats: %s/api/stats\nShares for %s: %s/api/miner/%s\nPayout history: %s/api/payouts\n' \
    "$pool_api" "$address" "$pool_api" "$address" "$pool_api"
  "${worker_container[@]}" --gpus "device=$gpu" "$pool_image" /opt/pool-worker/run_worker.py \
    --pool "$pool" --address "$address" "${once[@]}"
fi
