#!/usr/bin/env bash
# Runs upstream's fast static checks (scripts/verify-local.py) on Treelab: every check but
# config-schema, which compares the embedded cmux.json schema with web/data/cmux.schema.json,
# a file of the BUSL folders this fork does not ship (scripts/treelab/merge-upstream.sh keeps
# them out). The embedded copy, CmuxConfigSchema.generated.swift, stays as upstream generated it.
#
# First, Treelab's own working-folder checks, so an upstream merge that brings back a
# hard-coded ~/.cmuxterm (Swift or terminal script) turns this red: the guard on the tree, its
# fixture test, and the Claude wrapper and shell integration tests under CMUX_USER_STATE_DIR.
# Then the keychain-name guard and its test, so a merge that brings back one of cmux's keychain
# names (resume-approval secret, legacy socket password) turns this red too. Then the Exigence
# guard and its test, so a merge that drops or changes the product requirement heading
# AGENTS.md (CLAUDE.md) turns this red as well.
# The Application Support guard and its test, so a merge that brings back a hard-coded
# `Application Support/cmux` folder or cmux's Release config identifier turns this red, and the
# Codex wrapper test, so its Computer Use switch is read in the brand's folder. The Claude wrapper
# and Ghostty helper tests, so its command cache and the helper's crash reports stay Treelab's.
# The displayed-folders guard and its test, so a merge that brings a help, settings, message or
# agent-prompt text naming a cmux folder outside AppBranding.withOwnFolders turns this red.
#
# The idle CPU measure's offline test (lane repos-processeur), so a change to idle-cpu.sh or its probes that
# breaks the arithmetic, the cause ranking or a refusal turns this red without launching Treelab.
# Then the offline test of idle-budget.sh, the delivery check that runs the three idle cases on one build, so a change
# that lets an over, invalid or refused case pass as green turns this red (it runs a fake idle-cpu.sh, never Treelab).
#
# The entitlement and network-host guards and their tests (lane audit-moteur), so a merge that changes
# the macOS entitlements Treelab signs with or the way it signs, or names a new host in the shipped code, turns this red
# until check-entitlements.allow or check-hosts.allow says so.
#
# The engine speed measure's offline test (lane audit-moteur), so a change to engine-perf.py or its probe that
# breaks the statistics, a budget verdict, a refusal or the probe's build turns this red without launching Treelab.
# Then the offline tests of the hidden-mode bench and of the app access check with its team stand-in (lane
# audit-moteur), so a change that lets a measuring tool drive the engine outside the team's stand-in, launch it in
# another socket mode than cmuxOnly, or lose a stop signal on its way to the run turns this red without launching it.
#
# The doors test (lane portes-moteur), so a change that lets a built app offer itself to macOS again (links, "Open
# With", Services, scripts) past check-identity.sh turns this red without building it.
#
# The build inputs test (lane audit-moteur), so a change that lets the build download its terminal, take a cache it
# has not checked or move a package past its pin turns this red. Then the upstream merge script's test. The guard
# itself comes before every other check, so an upstream merge that changes what the build runs, committed without its
# review, turns this red before any of it runs.
#
# The third-party guard and its tests (lane audit-moteur), so a bundled library or vendored package that changes or
# arrives without its manifest entry (third-party.json: version, origin, sha256), a Rust crate of the app built past its
# Cargo.lock or on a moving Rust version, or a ghostty helper built with its crash reporter turns this red.
#
# Usage: scripts/treelab/verify.sh [extra verify-local.py options]
# Exits 1 at the first red Treelab check, otherwise with verify-local.py's code.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
EXCLUDED_CHECKS=(config-schema)
TREELAB_CHECKS=(
  "python3 -I scripts/treelab/build-chain.py --check"
  "bash scripts/treelab/check-state-dir.sh"
  "bash scripts/treelab/test-check-state-dir.sh"
  "python3 scripts/treelab/test-wrapper-state-dir.py"
  "python3 scripts/treelab/test-shell-state-dir.py"
  "bash scripts/treelab/check-keychain-names.sh"
  "bash scripts/treelab/test-check-keychain-names.sh"
  "bash scripts/treelab/check-app-support.sh"
  "bash scripts/treelab/test-check-app-support.sh"
  "bash scripts/treelab/test-codex-wrapper-cua-setting.sh"
  "bash scripts/treelab/test-claude-wrapper-cache-dir.sh"
  "bash scripts/treelab/test-ghostty-helper-crash-dir.sh"
  "python3 scripts/treelab/check-displayed-folders.py"
  "python3 scripts/treelab/test-check-displayed-folders.py"
  "bash scripts/treelab/check-exigence.sh"
  "bash scripts/treelab/test-check-exigence.sh"
  "bash scripts/treelab/test-idle-cpu.sh"
  "bash scripts/treelab/test-idle-budget.sh"
  "python3 scripts/treelab/check-entitlements.py"
  "python3 scripts/treelab/test-check-entitlements.py"
  "bash scripts/treelab/test-sign-engine.sh"
  "python3 scripts/treelab/check-hosts.py"
  "python3 scripts/treelab/test-check-hosts.py"
  "python3 scripts/treelab/test-engine-perf.py"
  "bash scripts/treelab/test-hidden-mode-check.sh"
  "bash scripts/treelab/test-app-access-check.sh"
  "bash scripts/treelab/test-app-doors.sh"
  "bash scripts/treelab/test-build-inputs.sh"
  "bash scripts/treelab/test-merge-upstream.sh"
  "python3 -I scripts/treelab/check-third-party.py"
  "python3 scripts/treelab/test-check-third-party.py"
  "bash scripts/treelab/test-nucleo-build.sh"
)

cd "$ROOT"
for check in "${TREELAB_CHECKS[@]}"; do
  echo "==> treelab: $check"
  # The checks build their own fixture environment; an inherited CMUX_* must not steer them.
  env $(env | sed -nE 's/^(CMUX_[A-Za-z0-9_]*)=.*/-u \1/p') $check \
    || { echo "error: treelab check failed: $check" >&2; exit 1; }
done

checks=()
while IFS= read -r name; do
  skip=0
  for excluded in "${EXCLUDED_CHECKS[@]}"; do [[ "$name" == "$excluded" ]] && skip=1; done
  ((skip)) || checks+=(--only "$name")
done < <(python3 scripts/verify-local.py --all --list 2>/dev/null \
  | sed -nE 's/^([a-z0-9-]+): .+ \[(static_analysis|tests)\]$/\1/p')

((${#checks[@]} > 0)) || { echo "error: no check listed by scripts/verify-local.py --list" >&2; exit 1; }
echo "==> verify-local.py: $((${#checks[@]} / 2)) checks (excluded: ${EXCLUDED_CHECKS[*]})"
exec python3 scripts/verify-local.py "${checks[@]}" "$@"
