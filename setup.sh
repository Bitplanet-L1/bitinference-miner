#!/usr/bin/env bash
set -euo pipefail
umask 077

release=v1.5.7-kit.1
archive=bitinference-linux-amd64.tar.gz
checksum=7ad0a29c0e926ca8031ee986ff93c5ff386daa4e5a5d721af19b0366b6431ec4
downloads="https://github.com/Bitplanet-L1/bitinference-miner/releases/download/$release"
root="${XDG_DATA_HOME:-$HOME/.local/share}/bitinference-miner"
script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  cat <<'EOF'
Usage: ./setup.sh --wallet-only

Create a local mainnet wallet on Linux x86-64. You will set a wallet passphrase
on the terminal. To automate, pass a single line through an inherited file
descriptor and set BIN_WALLET_PASSPHRASE_FD to its number.
EOF
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  --wallet-only) [[ $# -eq 1 ]] || { usage >&2; exit 2; } ;;
  *) usage >&2; exit 2 ;;
esac

[[ $(uname -s) == Linux && $(uname -m) == x86_64 ]] || {
  printf '%s\n' 'Use a Linux x86-64 host (Ubuntu 24.04 or compatible glibc 2.39+).' >&2
  exit 1
}
for command in curl sha256sum tar python3 getconf flock; do
  command -v "$command" >/dev/null || { printf 'Missing %s\n' "$command" >&2; exit 1; }
done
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
  trap 'rm -rf -- "$scratch"' EXIT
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
