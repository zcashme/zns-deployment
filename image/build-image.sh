#!/usr/bin/env bash
# Build the measured guest for one network from versions.toml.
#
#   ./image/build-image.sh mainnet
#   ./image/build-image.sh testnet
#
# Runs image/Containerfile with the versions.toml pins and writes
# build/bin/ (the six programs), build/vmlinuz, build/kernel.config,
# build/OVMF.amdsev.fd and build/zns-initrd.img. Everything is compiled
# from source in StageX images pinned by digest, so another machine that
# runs this at the same commit gets the same bytes.
#
# The network is one of versions.toml networks. It selects the zns-mint and
# zns-keygen features and the Zebra network and ports, so each network is
# its own image and its own measurement. The kernel and OVMF are the same for
# both, and must match kernel_vmlinuz_sha256 and ovmf_fd_sha256.
#
# Needs Docker with buildx. Chain databases, the seed capsule, and logs are
# not in this image.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSIONS="$ROOT/versions.toml"
BUILD="$ROOT/build"

toml_get() {
  local key="$1" line val
  line="$(grep -E "^${key}[[:space:]]*=" "$VERSIONS" | head -n 1 || true)"
  if [[ -z "$line" ]]; then
    echo "versions.toml is missing ${key}" >&2
    exit 1
  fi
  val="${line#*=}"
  val="${val#"${val%%[![:space:]]*}"}"
  val="${val%"${val##*[![:space:]]}"}"
  val="${val#\"}"
  val="${val%\"}"
  printf '%s' "$val"
}

if [[ "$#" -ne 1 ]]; then
  echo "usage: build-image.sh <network>" >&2
  exit 1
fi
NETWORK="$1"
if ! grep -E "^networks[[:space:]]*=" "$VERSIONS" | grep -qF "\"${NETWORK}\""; then
  echo "network ${NETWORK} is not in versions.toml networks" >&2
  exit 1
fi

# One line, the release tag, which the guest prints on the serial console.
# A release build sets ZNS_RELEASE. A checkout that is itself a tag uses that.
release="${ZNS_RELEASE:-}"
if [[ -z "$release" ]]; then
  release="$(git -C "$ROOT" describe --tags --exact-match 2>/dev/null || true)"
fi
if [[ -z "$release" ]]; then
  echo "no release tag; the guest will not name a release on the console" >&2
fi

# Read every pin before the build: an empty or missing one must stop it here,
# not reach docker as an empty build argument.
args=()
for key in \
  mint_repo \
  mint_commit \
  zebra_repo \
  zebra_commit \
  zebra_version \
  zebra_db_format \
  zebra_db_format_previous \
  kernel_version \
  kernel_source_sha256 \
  edk2_version \
  edk2_source_sha256 \
  sapling_spend_url \
  sapling_spend_sha256 \
  sapling_output_url \
  sapling_output_sha256; do
  value="$(toml_get "$key")"
  if [[ -z "$value" ]]; then
    echo "versions.toml ${key} is empty" >&2
    exit 1
  fi
  args+=(--build-arg "$(tr '[:lower:]' '[:upper:]' <<<"$key")=${value}")
done

out="$BUILD/image-${NETWORK}"
rm -rf "$out"
docker buildx build \
  --file "$ROOT/image/Containerfile" \
  --platform linux/amd64 \
  --target guest \
  --output "type=local,dest=${out}" \
  --build-arg "NETWORK=${NETWORK}" \
  --build-arg "RELEASE=${release}" \
  "${args[@]}" \
  "$ROOT"

sha256_file() {
  sha256sum "$1" | awk '{ print $1 }'
}

for pair in "vmlinuz:kernel_vmlinuz_sha256" "OVMF.amdsev.fd:ovmf_fd_sha256"; do
  file="${pair%%:*}"
  key="${pair#*:}"
  got="$(sha256_file "$out/$file")"
  expected="$(toml_get "$key")"
  if [[ "$got" != "$expected" ]]; then
    echo "${file} sha256 is ${got}; versions.toml ${key} is ${expected:-empty}" >&2
    exit 1
  fi
done

rm -rf "$BUILD/bin"
mkdir -p "$BUILD/bin"
cp "$out"/bin/* "$BUILD/bin/"
cp "$out/vmlinuz" "$out/kernel.config" "$out/OVMF.amdsev.fd" "$out/zns-initrd.img" "$BUILD/"
(cd "$BUILD" && sha256sum bin/* vmlinuz OVMF.amdsev.fd zns-initrd.img)
echo "wrote ${BUILD}/zns-initrd.img for ${NETWORK}"
