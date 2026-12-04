#!/usr/bin/env python3
"""Asks the .com and .ai registries whether <name>.com and <name>.ai are registered.

.com: Verisign's RDAP (the successor of whois), 200 = registered ("taken"), 404 = not ("free").
.ai: the registry's whois (whois.nic.ai, port 43), "Domain Name: ..." = taken, "Domain not found."
= free; its RDAP allows only a few hundred queries a day (then 429 with Retry-After ~24 h).
A registry sells nothing, so asking it tips off no reseller; "free" does not say the price: a
registrar may still sell a free .ai at a premium price.

Usage:
  scripts/treelab/domain-check.py [--owner] <name>...      names as arguments
  scripts/treelab/domain-check.py [--owner] - < list.tsv   one name per line, first tab-separated
                                                            column, blank lines and # comments skipped

Output (stdout, tab-separated): a header, then one line per name:
  name  label  com  ai      label = the name folded to a domain label (accents and capitals removed),
                            com/ai = free | taken | unknown
With --owner, one line per domain instead, to check who holds it and since when:
  name  label  tld  status  registrar  created
                            registrar = the registrar of record, created = the registry's creation
                            date (UTC); "-" when the domain is free or the record lacks the field.
A name repeated after folding is checked once. Exit: 0 every answer known, 1 at least one
"unknown" (registry error after the retries, or a registry asking to wait more than a minute),
2 invalid name or usage (nothing asked).

Environment (tests): DOMAIN_CHECK_COM_URL (RDAP prefix the domain is appended to),
DOMAIN_CHECK_AI_WHOIS (host:port), DOMAIN_CHECK_WAIT (seconds before a retry, default 2).
"""

from __future__ import annotations

import http.client
import json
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


NONE = "-"  # registrar or creation date of a free domain, or missing from the record
Answer = tuple[str, str, str]  # (free | taken | unknown, registrar, created)
UNKNOWN: Answer = ("unknown", NONE, NONE)
FREE: Answer = ("free", NONE, NONE)


def clean(value: object) -> str:
    """A record field on one line (tabs and newlines would break the output), or "-"."""
    if not isinstance(value, str):
        return NONE
    return " ".join(value.split()) or NONE


def rdap_owner(body: bytes) -> tuple[str, str]:
    """(registrar, created) of an RDAP domain record: the "fn" of the entity whose role is
    registrar, the date of the "registration" event; "-" for what the record lacks."""
    try:
        record = json.loads(body)
    except (ValueError, RecursionError):
        return NONE, NONE

    def pick(read) -> str:
        try:
            return clean(read(record))
        except (AttributeError, KeyError, IndexError, TypeError, StopIteration):
            return NONE

    registrar = pick(lambda r: next(
        field[3] for entity in r["entities"] if "registrar" in entity.get("roles", ())
        for field in entity["vcardArray"][1] if field[0] == "fn"))
    created = pick(lambda r: next(
        event["eventDate"] for event in r["events"] if event.get("eventAction") == "registration"))
    return registrar, created


def whois_field(reply: str, key: str) -> str:
    """The value of the first "<key>: value" line of a whois reply (key without case), or "-".
    "Registrar WHOIS Server:" is not "Registrar:": the whole key before the colon must match."""
    for line in reply.splitlines():
        name, colon, value = line.partition(":")
        if colon and name.strip().lower() == key and value.strip():
            return clean(value)
    return NONE


def ask_com(label: str, owner: bool = False) -> Answer:
    """free | taken | unknown for <label>.com, retrying on 429, 5xx and network errors. The status
    alone says taken; only owner reads the record's body, so a body cut short is retried there."""
    request = urllib.request.Request(f"{COM_RDAP}{label}.com", headers={"Accept": "application/rdap+json"})
    for attempt in range(ATTEMPTS):
        try:
            with urllib.request.urlopen(request, timeout=20) as response:
                if response.status != 200:
                    return UNKNOWN
                if not owner:
                    return ("taken", NONE, NONE)
                return ("taken", *rdap_owner(response.read()))
        except urllib.error.HTTPError as error:
            if error.code == 404:
                return FREE
            if error.code != 429 and error.code < 500:
                return UNKNOWN
            retry_after = error.headers.get("Retry-After", "") if error.headers else ""
            if retry_after.isdigit() and int(retry_after) > LONGEST_WAIT:
                return UNKNOWN
            pause(attempt, float(retry_after) if retry_after.isdigit() else None)
        except (urllib.error.URLError, http.client.HTTPException, TimeoutError, OSError):
            pause(attempt)
    return UNKNOWN


def ask_ai(label: str) -> Answer:
    """free | taken | unknown for <label>.ai; a reply that is no answer (rate limit) is retried."""
    host, _, port = AI_WHOIS.rpartition(":")
    for attempt in range(ATTEMPTS):
        try:
            with socket.create_connection((host, int(port)), timeout=20) as conn:
                conn.sendall(f"{label}.ai\r\n".encode())
                chunks = []
                while chunk := conn.recv(4096):
                    chunks.append(chunk)
            raw = b"".join(chunks).decode(errors="replace")
            reply = raw.lower()
            if "domain not found" in reply:
                return FREE
            if f"domain name: {label}.ai" in reply:
                return ("taken", whois_field(raw, "registrar"), whois_field(raw, "creation date"))
        except OSError:
            pass
        pause(attempt)
    return UNKNOWN


TLDS = ("com", "ai")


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
    owner = argv[:1] == ["--owner"]
    if owner:
        argv = argv[1:]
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
            (label, tld): pool.submit(ask_com, label, owner) if tld == "com" else pool.submit(ask_ai, label)
            for _, label in pairs for tld in TLDS
        }
        unknown = 0
        if owner:
            print("name\tlabel\ttld\tstatus\tregistrar\tcreated")
            for name, label in pairs:
                for tld in TLDS:
                    status, registrar, created = answers[(label, tld)].result()
                    unknown += status == "unknown"
                    print(f"{name}\t{label}\t{tld}\t{status}\t{registrar}\t{created}")
        else:
            print("name\tlabel\tcom\tai")
            for name, label in pairs:
                com, ai = (answers[(label, tld)].result()[0] for tld in TLDS)
                unknown += (com == "unknown") + (ai == "unknown")
                print(f"{name}\t{label}\t{com}\t{ai}")
    if unknown:
        print(f"warning: {unknown} unknown answer(s), run those names again", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
