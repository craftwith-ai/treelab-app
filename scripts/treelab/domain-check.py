#!/usr/bin/env python3
"""Asks the .com and .ai registries whether <name>.com and <name>.ai are registered.

.com: Verisign's RDAP (the successor of whois), 200 = registered ("taken"), 404 = not ("free").
.ai: the registry's whois (whois.nic.ai, port 43), "Domain Name: ..." = taken, "Domain not found."
= free; its RDAP allows only a few hundred queries a day (then 429 with Retry-After ~24 h).
A registry sells nothing, so asking it tips off no reseller; "free" does not say the price: a
registrar may still sell a free .ai at a premium price.

Usage:
  scripts/treelab/domain-check.py <name>...      names as arguments
  scripts/treelab/domain-check.py - < list.tsv   one name per line, first tab-separated column,
                                                  blank lines and # comments skipped

Output (stdout, tab-separated): a header, then one line per name:
  name  label  com  ai      label = the name folded to a domain label (accents and capitals removed),
                            com/ai = free | taken | unknown
A name repeated after folding is checked once. Exit: 0 every answer known, 1 at least one
"unknown" (registry error after the retries, or a registry asking to wait more than a minute),
2 invalid name or usage (nothing asked).

Environment (tests): DOMAIN_CHECK_COM_URL (RDAP prefix the domain is appended to),
DOMAIN_CHECK_AI_WHOIS (host:port), DOMAIN_CHECK_WAIT (seconds before a retry, default 2).
"""

from __future__ import annotations

import http.client
import os
import re
import socket
import sys
import time
import unicodedata
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor

COM_RDAP = os.environ.get("DOMAIN_CHECK_COM_URL", "https://rdap.verisign.com/com/v1/domain/")
AI_WHOIS = os.environ.get("DOMAIN_CHECK_AI_WHOIS", "whois.nic.ai:43")
WAIT = float(os.environ.get("DOMAIN_CHECK_WAIT", "2"))
JOBS = 4  # parallel queries: few at a time, registries limit the rate
ATTEMPTS = 4
LONGEST_WAIT = 60  # a registry asking to wait longer than this is answered "unknown" at once
LABEL = re.compile(r"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$")
# letters NFKD does not decompose into a base letter and an accent
TRANSLIT = str.maketrans({
    "ø": "o", "Ø": "O", "æ": "ae", "Æ": "AE", "œ": "oe", "Œ": "OE", "ß": "ss", "ẞ": "SS",
    "ł": "l", "Ł": "L", "đ": "d", "Đ": "D", "ð": "d", "Ð": "D", "þ": "th", "Þ": "TH",
})


def fold(name: str) -> str:
    """'Barnabé' -> 'barnabe', 'Bjørn' -> 'bjorn': accents removed, letters transliterated, lower case."""
    decomposed = unicodedata.normalize("NFKD", name.strip().translate(TRANSLIT))
    return "".join(c for c in decomposed if not unicodedata.combining(c)).lower()


def pause(attempt: int, delay: float | None = None) -> None:
    if attempt + 1 < ATTEMPTS:
        time.sleep(WAIT * (attempt + 1) if delay is None else delay)


def ask_com(label: str) -> str:
    """free | taken | unknown for <label>.com, retrying on 429, 5xx and network errors."""
    request = urllib.request.Request(f"{COM_RDAP}{label}.com", headers={"Accept": "application/rdap+json"})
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
            if retry_after.isdigit() and int(retry_after) > LONGEST_WAIT:
                return "unknown"
            pause(attempt, float(retry_after) if retry_after.isdigit() else None)
        except (urllib.error.URLError, http.client.HTTPException, TimeoutError, OSError):
            pause(attempt)
    return "unknown"


def ask_ai(label: str) -> str:
    """free | taken | unknown for <label>.ai; a reply that is no answer (rate limit) is retried."""
    host, _, port = AI_WHOIS.rpartition(":")
    for attempt in range(ATTEMPTS):
        try:
            with socket.create_connection((host, int(port)), timeout=20) as conn:
                conn.sendall(f"{label}.ai\r\n".encode())
                chunks = []
                while chunk := conn.recv(4096):
                    chunks.append(chunk)
            reply = b"".join(chunks).decode(errors="replace").lower()
            if "domain not found" in reply:
                return "free"
            if f"domain name: {label}.ai" in reply:
                return "taken"
        except OSError:
            pass
        pause(attempt)
    return "unknown"


ASK = {"com": ask_com, "ai": ask_ai}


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
            (label, tld): pool.submit(ASK[tld], label) for _, label in pairs for tld in ASK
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
