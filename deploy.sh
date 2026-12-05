#!/usr/bin/env bash
# Usage: ./deploy.sh [branch-or-tag]   (defaults to main)
# Run from the repo root on your local machine.
# Requires SSH access to nf-ts-deb and the root password of the VM.
#
# Also uploads the tutorial video (not in git) when tutorial/video/build/ has
# one that differs from the VM's copy — see docs/deployment.md.
set -euo pipefail

VM="nf-ts-deb"
APP_DIR="/opt/containers/scenex"
BRANCH="${1:-main}"
# The VM clones over HTTPS (public repo, no credentials needed). Local dev
# uses SSH for pushing — deliberately decoupled.
REPO_URL="https://github.com/schub/scenex.git"

VIDEO_BUILD="tutorial/video/build"
VIDEO_FILES=(scenex-tutorial.mp4 scenex-tutorial.vtt)
VIDEO_DIR="$APP_DIR/media/tutorial"
VIDEO_STAGE="/tmp/scenex-tutorial"

sha256() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }

echo "==> Syncing server scripts to $VM..."
# Copy as your regular SSH user into /tmp, then su copies them to APP_DIR.
scp server/update.sh server/compose.yml "$VM:/tmp/"

# The tutorial video: upload only the files that changed (compared by checksum).
CHANGED=()
if [ -f "$VIDEO_BUILD/scenex-tutorial.mp4" ]; then
  REMOTE_SUMS=$(ssh "$VM" "rm -rf $VIDEO_STAGE && mkdir -p $VIDEO_STAGE && cd $VIDEO_DIR 2>/dev/null && sha256sum ${VIDEO_FILES[*]} 2>/dev/null" || true)
  for f in "${VIDEO_FILES[@]}"; do
    [ -f "$VIDEO_BUILD/$f" ] || continue
    grep -q "^$(sha256 "$VIDEO_BUILD/$f")  $f\$" <<<"$REMOTE_SUMS" || CHANGED+=("$VIDEO_BUILD/$f")
  done
  if [ ${#CHANGED[@]} -gt 0 ]; then
    echo "==> Uploading the tutorial video: ${CHANGED[*]##*/}..."
    scp "${CHANGED[@]}" "$VM:$VIDEO_STAGE/"
  else
    echo "==> Tutorial video unchanged."
  fi
fi

echo "==> Installing scripts and triggering deploy (you will be prompted for the root password)..."
ssh -t "$VM" "su - -c '
  set -e
  cp /tmp/update.sh $APP_DIR/update.sh
  chmod +x $APP_DIR/update.sh
  cp /tmp/compose.yml $APP_DIR/compose.yml
  bash $APP_DIR/update.sh $BRANCH $REPO_URL
  if [ -n \"\$(ls -A $VIDEO_STAGE 2>/dev/null)\" ]; then
    echo \"==> Installing the tutorial video...\"
    install -d -o 65534 -g 65534 $VIDEO_DIR
    install -o 65534 -g 65534 -m 644 $VIDEO_STAGE/* $VIDEO_DIR/
  fi
  rm -rf $VIDEO_STAGE
'"
