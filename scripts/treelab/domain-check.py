#!/usr/bin/env python3
"""Asks the .com and .ai registries whether <name>.com and <name>.ai are registered.

The registries answer through RDAP (the successor of whois): 200 = registered ("taken"),
404 = not registered ("free"). A registry sells nothing, so asking it tips off no reseller;
"free" does not say the price: a registrar may still sell a free .ai at a premium price.

Usage:
  scripts/treelab/domain-check.py <name>...      names as arguments
  scripts/treelab/domain-check.py - < list.tsv   one name per line, first tab-separated column,
                                                  blank lines and # comments skipped

Output (stdout, tab-separated): a header, then one line per name:
  name  label  com  ai      label = the name folded to a domain label (accents and capitals removed),
                            com/ai = free | taken | unknown
A name repeated after folding is checked once. Exit: 0 every answer known, 1 at least one
"unknown" (registry error after the retries), 2 invalid name or usage (nothing asked).

Environment (tests): DOMAIN_CHECK_COM_URL, DOMAIN_CHECK_AI_URL (prefix the domain is appended to),
DOMAIN_CHECK_WAIT (seconds before a retry, default 2), DOMAIN_CHECK_JOBS (parallel requests, default 4).
"""

from __future__ import annotations

import os
import re
import sys
import time
import unicodedata
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor

REGISTRIES = {
    "com": os.environ.get("DOMAIN_CHECK_COM_URL", "https://rdap.verisign.com/com/v1/domain/"),
    "ai": os.environ.get("DOMAIN_CHECK_AI_URL", "https://rdap.identitydigital.services/rdap/domain/"),
}
WAIT = float(os.environ.get("DOMAIN_CHECK_WAIT", "2"))
JOBS = max(1, int(os.environ.get("DOMAIN_CHECK_JOBS", "4")))
ATTEMPTS = 4
LABEL = re.compile(r"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$")


def fold(name: str) -> str:
    """'Barnabé' -> 'barnabe': accents removed, lower case, nothing else changed."""
    decomposed = unicodedata.normalize("NFKD", name.strip())
    return "".join(c for c in decomposed if not unicodedata.combining(c)).lower()


def ask(tld: str, label: str) -> str:
    """free | taken | unknown for <label>.<tld>, retrying on 429, 5xx and network errors."""
    url = f"{REGISTRIES[tld]}{label}.{tld}"
    request = urllib.request.Request(url, headers={"Accept": "application/rdap+json"})
    for attempt in range(ATTEMPTS):
        try:
            with urllib.request.urlopen(request, timeout=20) as response:
                return "taken" if response.status == 200 else "unknown"
        except urllib.error.HTTPError as error:
            if error.code == 404:
                return "free"
            if error.code != 429 and error.code < 500:
                return "unknown"
            retry_after = error.headers.get("Retry-After", "") if error.headers else ""
            delay = float(retry_after) if retry_after.isdigit() else WAIT * (attempt + 1)
            if attempt + 1 < ATTEMPTS:
                time.sleep(min(delay, 30))
            continue
        except (urllib.error.URLError, TimeoutError, OSError):
            if attempt + 1 < ATTEMPTS:
                time.sleep(WAIT * (attempt + 1))
            continue
    return "unknown"


def read_names(argv: list[str]) -> list[str]:
    if argv == ["-"]:
        names = []
        for line in sys.stdin:
            first = line.rstrip("\n").split("\t", 1)[0].strip()
            if first and not first.startswith("#"):
                names.append(first)
        return names
    return argv


def main(argv: list[str]) -> int:
    if not argv or argv[0] in ("-h", "--help"):
        print(__doc__.strip(), file=sys.stderr)
        return 2
    names = read_names(argv)
    pairs: list[tuple[str, str]] = []
    seen: set[str] = set()
    invalid = []
    for name in names:
        label = fold(name)
        if not LABEL.match(label):
            invalid.append(name)
        elif label not in seen:
            seen.add(label)
            pairs.append((name, label))
    if invalid:
        print("error: not a domain label: " + ", ".join(repr(n) for n in invalid), file=sys.stderr)
        return 2
    if not pairs:
        print("error: no name to check", file=sys.stderr)
        return 2

    with ThreadPoolExecutor(max_workers=JOBS) as pool:
        answers = {
            (label, tld): pool.submit(ask, tld, label) for _, label in pairs for tld in REGISTRIES
        }
        print("name\tlabel\tcom\tai")
        unknown = 0
        for name, label in pairs:
            com, ai = answers[(label, "com")].result(), answers[(label, "ai")].result()
            unknown += (com == "unknown") + (ai == "unknown")
            print(f"{name}\t{label}\t{com}\t{ai}")
    if unknown:
        print(f"warning: {unknown} unknown answer(s), run those names again", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
