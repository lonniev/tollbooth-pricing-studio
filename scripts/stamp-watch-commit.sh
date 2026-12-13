#!/bin/sh
# Stamp a short git commit into the Watch bundle so All Clear can show it.
# TestFlight exports GIT_COMMIT. GitHub Actions also sets GITHUB_SHA. A local
# build asks git. The face omits anything that is not a hex sha.
dest="${TARGET_BUILD_DIR}/${WRAPPER_NAME}/GitCommit.txt"
mkdir -p "$(dirname "$dest")"
raw="${GIT_COMMIT:-${GITHUB_SHA:-}}"
if [ -z "$raw" ]; then
  raw=$(git -C "${SRCROOT}" rev-parse HEAD 2>/dev/null || true)
fi
commit=$(printf '%s' "$raw" | tr 'A-F' 'a-f' | tr -cd '0-9a-f' | cut -c1-7)
case "$commit" in
  [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
  *) commit="" ;;
esac
printf '%s' "$commit" > "$dest"
