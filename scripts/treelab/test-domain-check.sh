#!/usr/bin/env bash
# Tests scripts/treelab/domain-check.py against a fake registry served on 127.0.0.1 (no network):
# .com through RDAP (HTTP), .ai through whois (TCP port 43 protocol), as the real registries.
#   A. registered is "taken", unregistered is "free", for .com and .ai separately;
#   B. a 429 (.com) or a reply that is not an answer (.ai) is retried and the next answer counts;
#   C. a lasting server error gives "unknown" and exit 1;
#   D. accents and capitals are folded ("Barnabé" -> barnabe) and a repeated name is checked once;
#   E. names read from stdin: first tab-separated column, blank lines and # comments skipped;
#   F. an invalid name ("jean pierre") exits 2 before any request reaches the registry;
#   G. a 429 asking to wait a day (Retry-After 85765) gives "unknown" at once, without waiting
#      (run under a 15 s watchdog, so a regression fails instead of sleeping a day);
#   H. a reply that is not HTTP at all (bad status line) gives "unknown" and exit 1, not a crash;
#   I. letters with no accent to strip are transliterated (Bjørn -> bjorn, Mirosław -> miroslaw,
#      Ægir -> aegir, Gauß -> gauss) instead of refusing the whole list;
#   J. --owner prints one line per domain with the registrar and the creation date read from the
#      RDAP record (.com: the entity whose role is registrar, the "registration" event) and from the
#      whois reply (.ai: "Registrar:", not "Registrar WHOIS Server:", and "Creation Date:"), with the
#      registrar's own capitals; "-" for a free domain or a missing field; a lasting error stays
#      "unknown" with exit 1;
#   K. the default mode answers from the RDAP status alone: a 200 whose body is cut short ("coupe")
#      stays "taken" with exit 0, while --owner, which needs the record, retries then says "unknown";
#      a body nested too deep to parse ("profond") gives "taken - -" under --owner, not a traceback.
# Usage: scripts/treelab/test-domain-check.sh   (exit 0 = all pass)
set -euo pipefail

SCRIPT="${DOMAIN_CHECK_SCRIPT:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/domain-check.py}"   # override: red check
WORK="$(mktemp -d "${TMPDIR:-/tmp}/treelab-domain-check-test.XXXXXX")"
SERVER_PID=""
cleanup() {
  if [[ -n "$SERVER_PID" ]]; then kill "$SERVER_PID" 2>/dev/null || true; wait "$SERVER_PID" 2>/dev/null || true; fi
  rm -rf "$WORK"
}
trap cleanup EXIT

failures=0
pass() { echo "ok: $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
expect() { local label="$1"; shift; if "$@"; then pass "$label"; else fail "$label"; fi; }
no_traceback() { ! grep -q Traceback "$1"; }

# The fake registry. .com: GET /com/<label>.com answers the RDAP code of the table. .ai: a whois
# query "<label>.ai" answers "Domain Name: ..." (taken) or "Domain not found." (free). Every query
# is logged. "lent" first gets a 429 (.com) and a rate-limit text (.ai), then its real answer;
# "panne" always gets 500 for .com; "quota" always gets 429 with Retry-After 85765 for .com;
# "casse" always gets a line that is not HTTP for .com; "hosted" is registered at Hostinger on both,
# with a full RDAP record (a registrant entity listed before the registrar) and a full whois reply.
cat >"$WORK/registry.py" <<'PY'
import http.server, json, os, socketserver, sys, threading
com = {"alpha": 200, "bravo": 404, "lent": 404, "panne": 500, "barnabe": 404, "quota": 429, "hosted": 200}
ai_taken = {"bravo", "lent", "hosted"}
HOSTED_RDAP = json.dumps({
    "objectClassName": "domain", "ldhName": "HOSTED.COM",
    "entities": [
        {"roles": ["registrant"], "vcardArray": ["vcard", [["version", {}, "text", "4.0"], ["fn", {}, "text", "Someone Else"]]]},
        {"roles": ["registrar"], "vcardArray": ["vcard", [["version", {}, "text", "4.0"], ["fn", {}, "text", "Hostinger Operations, UAB"]]]},
    ],
    "events": [
        {"eventAction": "expiration", "eventDate": "2028-11-30T09:12:00Z"},
        {"eventAction": "registration", "eventDate": "2026-11-30T09:12:00Z"},
    ],
}).encode()
HOSTED_WHOIS = ("Domain Name: hosted.ai\r\nRegistrar WHOIS Server: whois.hostinger.com\r\n"
                "Updated Date: 2026-11-30T09:13:05Z\r\nCreation Date: 2026-11-30T09:13:00Z\r\n"
                "Registrar: Hostinger Operations, UAB\r\nRegistrar IANA ID: 1636\r\n")
seen = set()
lock = threading.Lock()
log_path, port_path = sys.argv[1], sys.argv[2]

def log(line):
    with lock, open(log_path, "a") as f:
        f.write(line + "\n")

def first_time(key):
    with lock:
        if key in seen:
            return False
        seen.add(key)
        return True

class Rdap(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        domain = self.path.strip("/").split("/")[-1]
        label = domain.rsplit(".", 1)[0]
        log(f"com {domain}")
        if label == "casse":
            self.wfile.write(b"NOT-HTTP\r\n\r\n")
            return
        if label in ("coupe", "profond"):
            body = b'{"ent' if label == "coupe" else b"[" * 200000
            self.send_response(200)
            self.send_header("Content-Length", "500" if label == "coupe" else str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            self.close_connection = True
            return
        code = com.get(label, 404)
        if label == "lent" and first_time(("com", label)):
            code = 429
        self.send_response(code)
        if label == "quota":
            self.send_header("Retry-After", "85765")
        self.send_header("Content-Type", "application/rdap+json")
        self.end_headers()
        self.wfile.write(HOSTED_RDAP if label == "hosted" else b"{}")

    def log_message(self, *args):
        pass

class Whois(socketserver.StreamRequestHandler):
    def handle(self):
        domain = self.rfile.readline().decode().strip()
        label = domain.rsplit(".", 1)[0]
        log(f"ai {domain}")
        if label == "lent" and first_time(("ai", label)):
            reply = "Query rate limit exceeded, try again later.\r\n"
        elif label == "hosted":
            reply = HOSTED_WHOIS
        elif label in ai_taken:
            reply = f"Domain Name: {domain}\r\nRegistrar: Example\r\n"
        else:
            reply = "Domain not found.\r\n>>> Last update of WHOIS database <<<\r\n"
        self.wfile.write(reply.encode())

class TcpServer(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True

rdap = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Rdap)
whois = TcpServer(("127.0.0.1", 0), Whois)
threading.Thread(target=whois.serve_forever, daemon=True).start()
with open(port_path + ".tmp", "w") as f:
    f.write(f"{rdap.server_address[1]} {whois.server_address[1]}\n")
os.replace(port_path + ".tmp", port_path)
rdap.serve_forever()
PY
: >"$WORK/requests.log"
python3 -I "$WORK/registry.py" "$WORK/requests.log" "$WORK/port" &
SERVER_PID=$!
for _ in $(seq 1 50); do [[ -s "$WORK/port" ]] && break; sleep 0.1; done
[[ -s "$WORK/port" ]] || { echo "FAIL: fake registry did not start" >&2; exit 1; }
read -r RDAP_PORT WHOIS_PORT <"$WORK/port"

export DOMAIN_CHECK_COM_URL="http://127.0.0.1:$RDAP_PORT/com/"
export DOMAIN_CHECK_AI_WHOIS="127.0.0.1:$WHOIS_PORT"
export DOMAIN_CHECK_WAIT=0

# run <name>: runs the script with the remaining arguments, stdout in $WORK/<name>.out, exit code in RC
run() {
  local name="$1"; shift
  set +e
  python3 "$SCRIPT" "$@" >"$WORK/$name.out" 2>"$WORK/$name.err"
  RC=$?
  set -e
}
# row <file> <label>: the tab-separated "label com ai" of that label in an output file
row() { awk -F'\t' -v l="$2" '$2 == l { print $2 "\t" $3 "\t" $4 }' "$1"; }

# A, B, D: one run over every kind of answer
run main alpha bravo lent Barnabé barnabe
expect "A/B/D: exit 0 when every answer is known (rc $RC)" test "$RC" -eq 0
expect "A: alpha.com registered = taken, alpha.ai unregistered = free" \
  test "$(row "$WORK/main.out" alpha)" = "$(printf 'alpha\ttaken\tfree')"
expect "A: bravo.com free, bravo.ai taken" \
  test "$(row "$WORK/main.out" bravo)" = "$(printf 'bravo\tfree\ttaken')"
expect "B: lent answered 429 then its real code (free, taken)" \
  test "$(row "$WORK/main.out" lent)" = "$(printf 'lent\tfree\ttaken')"
expect "D: Barnabé checked as barnabe, both free" \
  test "$(row "$WORK/main.out" barnabe)" = "$(printf 'barnabe\tfree\tfree')"
expect "D: the original spelling is kept in the first column" \
  grep -q "$(printf '^Barnabé\tbarnabe\t')" "$WORK/main.out"
expect "D: barnabe checked once (one line, one request per tld)" \
  test "$(grep -c "$(printf '\tbarnabe\t')" "$WORK/main.out")" -eq 1 -a "$(grep -c 'barnabe' "$WORK/requests.log")" -eq 2
expect "output starts with the header name/label/com/ai" \
  test "$(head -1 "$WORK/main.out")" = "$(printf 'name\tlabel\tcom\tai')"

# C: lasting server error
run panne panne
expect "C: a lasting 500 exits 1 (rc $RC)" test "$RC" -eq 1
expect "C: panne.com unknown, panne.ai still free" \
  test "$(row "$WORK/panne.out" panne)" = "$(printf 'panne\tunknown\tfree')"

# E: names from stdin
printf '# candidats\n\nAlpha\tgrec\tla première lettre\nbravo\n' >"$WORK/list.tsv"
set +e; python3 "$SCRIPT" - <"$WORK/list.tsv" >"$WORK/stdin.out" 2>"$WORK/stdin.err"; RC=$?; set -e
expect "E: stdin list exits 0 (rc $RC)" test "$RC" -eq 0
expect "E: two names read (comment and blank line skipped, first column only)" \
  test "$(($(wc -l <"$WORK/stdin.out")))" -eq 3
expect "E: Alpha read as alpha" test "$(row "$WORK/stdin.out" alpha)" = "$(printf 'alpha\ttaken\tfree')"

# F: invalid name, nothing asked
before="$(($(wc -l <"$WORK/requests.log")))"
run invalid alpha "jean pierre"
expect "F: an invalid name exits 2 (rc $RC)" test "$RC" -eq 2
expect "F: the error names the invalid name" grep -q 'jean pierre' "$WORK/invalid.err"
expect "F: no request reached the registry" test "$(($(wc -l <"$WORK/requests.log")))" -eq "$before"

# G: a registry asking to wait a day (watchdog: killed after 15 s, which fails the timing check)
started=$SECONDS
set +e
python3 "$SCRIPT" quota >"$WORK/quota.out" 2>"$WORK/quota.err" &
check_pid=$!
( sleep 15; kill "$check_pid" 2>/dev/null ) &
watchdog_pid=$!
wait "$check_pid"; RC=$?
kill "$watchdog_pid" 2>/dev/null; wait "$watchdog_pid" 2>/dev/null
set -e
elapsed=$((SECONDS - started))
expect "G: a day-long Retry-After exits 1 (rc $RC)" test "$RC" -eq 1
expect "G: quota.com unknown, quota.ai free" \
  test "$(row "$WORK/quota.out" quota)" = "$(printf 'quota\tunknown\tfree')"
expect "G: no wait for the day-long Retry-After (${elapsed} s, one .com request)" \
  test "$elapsed" -lt 10 -a "$(grep -c '^com quota.com$' "$WORK/requests.log")" -eq 1

# H: a reply that is not HTTP
run casse casse
expect "H: a bad status line exits 1 (rc $RC)" test "$RC" -eq 1
expect "H: casse.com unknown, casse.ai free" \
  test "$(row "$WORK/casse.out" casse)" = "$(printf 'casse\tunknown\tfree')"
expect "H: no traceback on stderr" no_traceback "$WORK/casse.err"

# I: letters with no decomposition
run translit Bjørn Mirosław Ægir Gauß
expect "I: transliterated names exit 0 (rc $RC)" test "$RC" -eq 0
expect "I: Bjørn -> bjorn" grep -q "$(printf '^Bjørn\tbjorn\t')" "$WORK/translit.out"
expect "I: Mirosław -> miroslaw" grep -q "$(printf '^Mirosław\tmiroslaw\t')" "$WORK/translit.out"
expect "I: Ægir -> aegir" grep -q "$(printf '^Ægir\taegir\t')" "$WORK/translit.out"
expect "I: Gauß -> gauss" grep -q "$(printf '^Gauß\tgauss\t')" "$WORK/translit.out"

# J: --owner, registrar and creation date per domain
# owner_row <file> <label> <tld>: the tab-separated "status registrar created" of that domain
owner_row() { awk -F'\t' -v l="$2" -v t="$3" '$2 == l && $3 == t { print $4 "\t" $5 "\t" $6 }' "$1"; }
run owner --owner Hosted bravo
expect "J: --owner exits 0 when every answer is known (rc $RC)" test "$RC" -eq 0
expect "J: header name/label/tld/status/registrar/created" \
  test "$(head -1 "$WORK/owner.out")" = "$(printf 'name\tlabel\ttld\tstatus\tregistrar\tcreated')"
expect "J: one line per domain (2 names x 2 tlds)" test "$(($(wc -l <"$WORK/owner.out")))" -eq 5
expect "J: hosted.com registrar from the registrar entity, date from the registration event" \
  test "$(owner_row "$WORK/owner.out" hosted com)" = "$(printf 'taken\tHostinger Operations, UAB\t2026-11-30T09:12:00Z')"
expect "J: hosted.ai registrar from 'Registrar:', date from 'Creation Date:', capitals kept" \
  test "$(owner_row "$WORK/owner.out" hosted ai)" = "$(printf 'taken\tHostinger Operations, UAB\t2026-11-30T09:13:00Z')"
expect "J: the original spelling is kept in the first column" \
  grep -q "$(printf '^Hosted\thosted\tcom\t')" "$WORK/owner.out"
expect "J: bravo.com free, no registrar nor date" \
  test "$(owner_row "$WORK/owner.out" bravo com)" = "$(printf 'free\t-\t-')"
expect "J: bravo.ai taken, registrar read, missing creation date is -" \
  test "$(owner_row "$WORK/owner.out" bravo ai)" = "$(printf 'taken\tExample\t-')"
run owner_panne --owner panne
expect "J: --owner with a lasting 500 exits 1 (rc $RC)" test "$RC" -eq 1
expect "J: panne.com unknown, no registrar nor date" \
  test "$(owner_row "$WORK/owner_panne.out" panne com)" = "$(printf 'unknown\t-\t-')"
run hosted_default hosted
expect "J: default output unchanged by the richer records (hosted taken taken)" \
  test "$(row "$WORK/hosted_default.out" hosted)" = "$(printf 'hosted\ttaken\ttaken')"
run owner_bare --owner alpha
expect "J: a taken .com whose record has no registrar nor date is 'taken - -' (rc $RC)" \
  test "$RC" -eq 0 -a "$(owner_row "$WORK/owner_bare.out" alpha com)" = "$(printf 'taken\t-\t-')"

# K: the body of the RDAP record matters only to --owner
run coupe coupe
expect "K: a 200 with a body cut short stays taken without --owner (rc $RC)" \
  test "$RC" -eq 0 -a "$(row "$WORK/coupe.out" coupe)" = "$(printf 'coupe\ttaken\tfree')"
run coupe_owner --owner coupe
expect "K: --owner retries a body cut short, then unknown with exit 1 (rc $RC)" \
  test "$RC" -eq 1 -a "$(owner_row "$WORK/coupe_owner.out" coupe com)" = "$(printf 'unknown\t-\t-')"
expect "K: --owner with a body cut short leaves no traceback" no_traceback "$WORK/coupe_owner.err"
run profond --owner profond
expect "K: a body nested too deep is 'taken - -' under --owner (rc $RC)" \
  test "$RC" -eq 0 -a "$(owner_row "$WORK/profond.out" profond com)" = "$(printf 'taken\t-\t-')"
expect "K: a body nested too deep leaves no traceback" no_traceback "$WORK/profond.err"

if ((failures > 0)); then echo "$failures failure(s)" >&2; exit 1; fi
echo "all domain-check tests pass"
