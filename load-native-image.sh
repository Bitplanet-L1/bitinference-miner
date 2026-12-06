#!/usr/bin/env bash
set -euo pipefail
umask 077

revision=ecaa70a647a2757ca8ebdc9c6a47769b231be665
image=ghcr.io/bitplanet-l1/bitinference-miner:native-ecaa70a
image_id=sha256:acc45d1def201e89d3fe35db840044f1c1c026cfc464db3e183436ec02b29f3c
release=https://github.com/Bitplanet-L1/bitinference-miner/releases/download/native-ecaa70a.1
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

for command in docker curl sha256sum zstd; do
  command -v "$command" >/dev/null || { printf 'Missing %s\n' "$command" >&2; exit 1; }
done
docker info --format '{{.ServerVersion}}' >/dev/null

inspect_image() {
  docker image inspect --format '{{.Id}} {{.Os}}/{{.Architecture}} {{index .Config.Labels "org.opencontainers.image.revision"}}' "$image"
}

expected="$image_id linux/amd64 $revision"
if [[ $(inspect_image 2>/dev/null || :) != "$expected" ]]; then
  scratch=$(mktemp -d)
  trap 'rm -rf -- "$scratch"' EXIT
  cd "$scratch"
  parts=()
  while read -r checksum part; do
    [[ "$checksum" =~ ^[0-9a-f]{64}$ && "$part" =~ ^native-ecaa70a\.tar\.zst\.part[0-9]{2}$ ]]
    curl -q --fail --silent --show-error --location --retry 3 --proto '=https' --max-time 1800 \
      --output "$part" "$release/$part"
    printf '%s  %s\n' "$checksum" "$part" | sha256sum -c -
    parts+=("$part")
  done < "$script_dir/native.SHA256SUMS"
  if (( ${#parts[@]} == 0 )); then
    printf '%s\n' 'The checksum list is empty.' >&2
    exit 1
  fi
  cat "${parts[@]}" | zstd --decompress --stdout | docker load
  [[ $(inspect_image) == "$expected" ]]
fi

docker run --rm --network none --entrypoint bitinference-gateway "$image" --help
printf '\nLoaded %s\n' "$image"
