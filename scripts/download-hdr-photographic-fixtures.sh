#!/usr/bin/env bash
# Download CC0 Nikon Z8 HDR photographic fixtures for opt-in acceptance tests.
# Primary fixture SHA256 (IMAGE_021.NEF):
#   2d2590cdb1b5f1b545f95ac078edc6442d77d6075062afae73ef3d62cc73d605
set -euo pipefail
ROOT="${1:-$(pwd)/work/camera-raw-parity/fixtures/hdr-photographic}"
PRIMARY_SHA256="2d2590cdb1b5f1b545f95ac078edc6442d77d6075062afae73ef3d62cc73d605"
PRIMARY_NAME="IMAGE_021.NEF"
mkdir -p "$ROOT/raw" "$ROOT/reference/hdr-png" "$ROOT/reference/sdr-png"
URL="https://media.githubusercontent.com/media/aaron-rust/hdr-sample-images/main/raw/${PRIMARY_NAME}"
DEST="$ROOT/raw/${PRIMARY_NAME}"
if [[ -f "$DEST" ]]; then
  ACTUAL=$(shasum -a 256 "$DEST" | awk '{print $1}')
  if [[ "$ACTUAL" == "$PRIMARY_SHA256" ]]; then
    echo "Fixture present: $DEST"
    exit 0
  fi
  echo "Checksum mismatch for $DEST (got $ACTUAL); re-downloading." >&2
  rm -f "$DEST"
fi
curl -fL "$URL" -o "$DEST"
ACTUAL=$(shasum -a 256 "$DEST" | awk '{print $1}')
if [[ "$ACTUAL" != "$PRIMARY_SHA256" ]]; then
  echo "Downloaded fixture failed checksum." >&2
  exit 1
fi
echo "Downloaded $DEST (CC0 — hdr-sample-images)"