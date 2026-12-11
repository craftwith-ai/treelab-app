#!/usr/bin/env bash
# Gives the build GhosttyKit.xcframework, the terminal, compiled on this Mac from the pinned ghostty submodule.
#
# Usage: CMUX_GHOSTTYKIT_CACHE_DIR=<dir> scripts/treelab/ghosttykit.sh
#
# Upstream's scripts/ensure-ghosttykit.sh does the work, left as upstream wrote it; around it:
# - nothing is downloaded (CMUX_GHOSTTYKIT_NO_PREBUILT=1);
# - nothing already there is taken on its name alone: a copy left in the ghostty folder is put away first, and a
#   compiled one in <dir> is reused only when its content still has the fingerprint written when it was compiled,
#   which is kept out of <dir>, in this repository's git folder;
# - a compilation starts from the sources alone, with none of what Zig keeps in the ghostty folder: its result is
#   reused by every checkout;
# - ghostty/zig-out, which that compilation also fills, is put away: the app's phases would take their themes and
#   shell files from it instead of this repository's.
# One run at a time per <dir>: the others wait.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CACHE="${CMUX_GHOSTTYKIT_CACHE_DIR:?CMUX_GHOSTTYKIT_CACHE_DIR is not set}"

mkdir -p "$CACHE"
CACHE="$(cd "$CACHE" && pwd -P)"
if [[ "${TREELAB_GHOSTTYKIT_LOCKED:-}" != 1 ]]; then
  TREELAB_GHOSTTYKIT_LOCKED=1 exec /usr/bin/lockf -k "$CACHE/.lock" "$BASH" "${BASH_SOURCE[0]}"
fi

cd "$ROOT"
die() { echo "error: GhosttyKit: $*" >&2; exit 1; }
# The fingerprint of a folder: the name and content of each file, the target of each link.
fingerprint() {
  (
    cd "$1"
    {
      find . -type f -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256
      find . -type l -print0 | LC_ALL=C sort -z | while IFS= read -r -d '' link; do
        printf 'link %s -> %s\n' "$link" "$(readlink "$link")"
      done
    } | shasum -a 256 | cut -c1-64
  )
}

GIT_FOLDER="$(cd "$(git rev-parse --git-common-dir)" && pwd -P)"
SEALS="$GIT_FOLDER/treelab/ghosttykit/$(printf '%s' "$CACHE" | shasum -a 256 | cut -c1-16)"
seal_of() { echo "$SEALS/$(basename "$1").sha256"; }

SHA="$(git -C ghostty rev-parse HEAD)"
compiled=""
for entry in "$CACHE/$SHA"-*; do
  [[ -e "$entry" || -L "$entry" ]] || continue
  if [[ "$entry" == *.lock ]]; then
    # Upstream's own lock: no other run holds it here, a stopped one left it.
    rmdir "$entry" 2>/dev/null || true
    continue
  fi
  seal="$(seal_of "$entry")"
  if [[ ! -L "$entry" && -d "$entry" && -f "$seal" && "$(cat "$seal")" == "$(fingerprint "$entry")" ]]; then
    compiled=1
    continue
  fi
  echo "==> $(basename "$entry"): not as compiled here, compiling it again"
  rm -rf "$entry"
done

put_away() { rm -rf "$ROOT/ghostty/macos/GhosttyKit.xcframework" "$ROOT/ghostty/zig-out"; }
put_away
if [[ -z "$compiled" ]]; then rm -rf "$ROOT/ghostty/.zig-cache" "$ROOT/ghostty/zig-pkg"; fi
# Upstream's script would link inside a folder of that name instead of replacing it.
rm -rf "$ROOT/GhosttyKit.xcframework"
CMUX_GHOSTTYKIT_CACHE_DIR="$CACHE" CMUX_GHOSTTYKIT_NO_PREBUILT=1 "$ROOT/scripts/ensure-ghosttykit.sh"
put_away

[[ -L "$ROOT/GhosttyKit.xcframework" ]] || die "$ROOT/GhosttyKit.xcframework is not a link"
entry="$(dirname "$(readlink "$ROOT/GhosttyKit.xcframework")")"
[[ "$(dirname "$entry")" == "$CACHE" && "$(basename "$entry")" == "$SHA"-* && -d "$entry" ]] ||
  die "the link leads out of $CACHE: $entry"
mkdir -p "$SEALS"
seal="$(seal_of "$entry")"
fingerprint "$entry" > "$seal.partial"
mv -f "$seal.partial" "$seal"
