#!/usr/bin/env python3
"""Names what an upstream merge changes in the build chain, so it is read before it runs on this Mac.

The build chain is what the build runs, or builds and signs with: scripts, the Xcode project, entitlements, package
manifests and pins, submodules. A change there runs on the Mac that holds the signing key, at the next build.

Usage: build-chain.py --staged              what the merge in progress changes (index against HEAD)
       build-chain.py <from> <to>           the same between two commits
       build-chain.py --check [--fork <commit>] [--since <commit>]
           every upstream merge since <since> carries its review: the fingerprint of what it changes, in a line
           `Build-chain-reviewed: <fingerprint>` of its message, or of a later commit of this fork (<fork> is this
           fork's first commit: a merge with a parent that does not come from it brings upstream in).
           An upstream merge in progress that changes the build chain has no review yet.
           It sees merges only: upstream squashed or cherry-picked into a commit of ours goes unseen, so an
           upstream merge is delivered as a merge.

The two first print CHAIN=<path> per file, CHAIN_FILES=, then CHAIN_DIGEST=<sha256> when there is one, rc 0.
--check prints UNREVIEWED=<merge> CHAIN_FILES= CHAIN_DIGEST= per merge without its review, then UNREVIEWED_MERGES=;
rc 1 when there is one. Usage or git error: rc 2.
"""

import fnmatch
import hashlib
import subprocess
import sys

FORK = "108d711c25eb1146afb4995de10b8439da81fd9b"  # lot-01, the first commit of this fork
SINCE = "e10845c01f3503b603c7eb49e570bf81e93a67d6"  # the merges before it were delivered without this review
TRAILER = "Build-chain-reviewed"

# Upper and lower case are the same here, as on the Mac's disk.
# Anything with one of these names in its path, wherever it is (a link of that name stands for the folder).
FOLDERS = {"scripts", ".cargo", ".swiftpm", "xcshareddata"}
# Any file with one of these names.
NAMES = (
    "*.pbxproj", "*.xcscheme", "*.xcconfig", "*.xcworkspacedata", "*.entitlements", "package.resolved",
    "package.swift", "package@swift-*.swift", ".gitmodules", "cargo.toml", "cargo.lock", "build.rs",
    "rust-toolchain", "rust-toolchain.toml", "go.mod", "go.sum", "build.zig", "build.zig.zon",
)
SUBMODULE = "160000"


class GitError(Exception):
    pass


def git(*args):
    done = subprocess.run(["git", *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if done.returncode != 0:
        raise GitError(f"git {args[0]}: {done.stderr.decode(errors='replace').strip()}")
    return done.stdout


def is_ancestor(old, new):
    code = subprocess.run(["git", "merge-base", "--is-ancestor", old, new], stderr=subprocess.DEVNULL).returncode
    if code not in (0, 1):
        raise GitError(f"git merge-base: {old} or {new} unknown")
    return code == 0


def in_chain(path, modes):
    parts = path.casefold().split("/")
    return (
        SUBMODULE in modes
        or any(part in FOLDERS for part in parts)
        or any(fnmatch.fnmatchcase(parts[-1], pattern) for pattern in NAMES)
    )


def changes(*diff):
    """The build-chain files of `git diff <diff>`: (path, "old mode, new mode, old blob, new blob, status")."""
    fields = git("diff", "--raw", "-z", "--no-abbrev", "--no-renames", "--no-ext-diff", "--ignore-submodules=none",
                 *diff, "--").split(b"\0")
    found = []
    for meta, path in zip(fields[0::2], fields[1::2]):
        meta, path = meta.decode(), path.decode(errors="surrogateescape")
        if in_chain(path, meta.lstrip(":").split()[:2]):
            found.append((path, meta))
    return sorted(found)


def digest(found):
    data = "".join(f"{meta}\0{path}\0" for path, meta in found)
    return hashlib.sha256(data.encode(errors="surrogateescape")).hexdigest()


def show(found):
    for path, _ in found:
        # One line per file, whatever its name holds.
        print("CHAIN=" + "".join(c if c.isprintable() else ascii(c)[1:-1] for c in path))
    print(f"CHAIN_FILES={len(found)}")
    if found:
        print(f"CHAIN_DIGEST={digest(found)}")


def merging():
    """The commits the merge in progress brings in; none without one."""
    path = git("rev-parse", "--git-path", "MERGE_HEAD").decode().strip()
    try:
        with open(path) as file:
            return file.read().split()
    except FileNotFoundError:
        return []


def check(fork, since):
    fork, since, head = (git("rev-parse", "--verify", f"{ref}^{{commit}}").decode().strip()
                         for ref in (fork, since, "HEAD"))
    if not is_ancestor(fork, since):
        raise GitError(f"{since} does not come from {fork}")
    # Commits that come from this fork's first one: ours, never upstream's, whose messages prove nothing.
    # A merge in progress counts with what it brings in.
    ours = ("--ancestry-path=" + fork, head, *merging(), "^" + since)
    reviewed = set(git("log", f"--format=%(trailers:key={TRAILER},valueonly)", *ours).decode(errors="replace").split())
    unreviewed = 0
    for merge in git("rev-list", "--merges", *ours).decode().split():
        parents = git("rev-list", "--parents", "-n", "1", merge).decode().split()[1:]
        own = [parent for parent in parents if is_ancestor(fork, parent)]
        if len(own) == len(parents):
            continue
        found = changes(own[0], merge)
        if found and digest(found) not in reviewed:
            unreviewed += 1
            print(f"UNREVIEWED={merge} CHAIN_FILES={len(found)} CHAIN_DIGEST={digest(found)}")
    for merge in merging():
        # Not committed, but its files are there, and they are what would run.
        found = [] if is_ancestor(fork, merge) else changes("HEAD")
        if found:
            unreviewed += 1
            print(f"UNREVIEWED={merge} CHAIN_FILES={len(found)} (merge in progress)")
    print(f"UNREVIEWED_MERGES={unreviewed}")
    if unreviewed:
        print("An upstream merge above changes what the build runs, with no review. Read it (git diff <merge>^1 <merge>;\n"
              "the files: build-chain.py <merge>^1 <merge>), then say so in a commit:\n"
              f'  git commit --allow-empty -m "..." --trailer "{TRAILER}: <CHAIN_DIGEST>"', file=sys.stderr)
    return 1 if unreviewed else 0


def usage(message):
    print(f"error: {message} (see --help)", file=sys.stderr)
    return 2


def main(args):
    if args in (["-h"], ["--help"]):
        print(__doc__.strip())
        return 0
    if args == ["--staged"]:
        show(changes("--cached", "HEAD"))
        return 0
    if args[:1] == ["--check"]:
        options = {"--fork": FORK, "--since": SINCE}
        rest = args[1:]
        while rest:
            if len(rest) < 2 or rest[0] not in options:
                return usage(f"unknown or incomplete option {rest[0]}")
            options[rest[0]] = rest[1]
            rest = rest[2:]
        return check(options["--fork"], options["--since"])
    if len(args) == 2 and not any(arg.startswith("-") for arg in args):
        show(changes(*(git("rev-parse", "--verify", f"{ref}^{{commit}}").decode().strip() for ref in args)))
        return 0
    return usage("--staged, --check or two commits expected")


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except GitError as error:
        print(f"error: {error}", file=sys.stderr)
        sys.exit(2)
