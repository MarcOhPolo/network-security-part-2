#!/bin/bash
# Collect labeled traces: tracer.sh -s SESSION -n VISITS [options] URL [URL ...]
#
# Meant to run INSIDE the victim container (as tbuser, no sudo): the capture is taken on
# eth0, i.e. between the victim and its relays, which is the observer in the threat model.
# Output goes to <outdir>/<session>/<label>_<NNN>.pcap plus visits.jsonl, the same layout
# as capture.py, so convert.py works on it unchanged.
#
# Changes compared with the original tracer.sh
#   * No sudo, no venv creation (the image already has the pinned venv), no loopback capture.
#   * tcpdump is started by search.py after the browser is up (this script no longer kills a
#     background sudo PID, which was not tcpdump's PID).
#   * Folder/label names keep the whole URL (the old cleanUrl turned every
#     en.wikipedia.org/... article into the single label "en").
#   * Rounds are interleaved and shuffled (visit every link once per round, random order,
#     random pause) so slow network drift does not line up with the labels.
#   * Failed visits (timeout, CAPTCHA, error page) are retried and never saved as traces.
#   * .onion URLs are refused unless -O is given (see the assignment's ethics constraint).

# No screen in the container: re-run under a virtual display, same size as capture.py.
if [ -z "${DISPLAY:-}" ]; then
  exec xvfb-run -a -s "-screen 0 1280x1024x24" bash "$0" "$@"
fi

showHelp() {
  cat <<'EOF'
Usage: tracer.sh -s SESSION [-n VISITS] [-t TBB_DIR] [-g GECKODRIVER] [-o OUTDIR]
                 [-w SETTLE_SECONDS] [-i IFACE] [-O] URL [URL ...]
  -s  session name, e.g. day1 (required)
  -n  visits per URL to collect in this run, appended to what exists (default 1)
  -t  Tor Browser folder (default: $TBB_PATH)
  -g  path to geckodriver (default: the one on PATH)
  -o  output root (default /work/traces)
  -w  settle time after page load in seconds (default 10)
  -i  capture interface (default eth0)
  -O  allow .onion URLs (only for an onion service you run yourself)
EOF
}

TBBPath="${TBB_PATH:-UNDEF}"
Iterations=1
OutRoot=/work/traces
Session=""
Settle=10
Iface=eth0
AllowOnion=false
MaxAttempts=3

while getopts "hs:n:t:g:o:w:i:O" opt; do
  case "$opt" in
  h | \?)
    showHelp
    exit 0
    ;;
  s) Session="$OPTARG" ;;
  n) Iterations="$OPTARG" ;;
  t) TBBPath="$OPTARG" ;;
  g) export PATH="$PATH:$(dirname "$(readlink -f "$OPTARG")")" ;;
  o) OutRoot="$OPTARG" ;;
  w) Settle="$OPTARG" ;;
  i) Iface="$OPTARG" ;;
  esac
done
shift $((OPTIND - 1))

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SessionDir="$OutRoot/$Session"

fail() {
  echo "ERROR: $*" >&2
  exit 1
}

[ -n "$Session" ] || fail "pass a session name with -s (see -h)"
[ "$#" -ge 1 ] || fail "pass at least one URL (see -h)"
[ -x "$TBBPath/Browser/firefox" ] || fail "Tor Browser not found at '$TBBPath' (use -t or set TBB_PATH)"
command -v geckodriver >/dev/null || fail "geckodriver not found (use -g)"
command -v tcpdump >/dev/null || fail "tcpdump not found"
(exec 3<>/dev/tcp/127.0.0.1/9050) 2>/dev/null || fail "nothing is listening on the Tor SOCKS port 9050; start tor first"
if [ -f /tmp/tor.log ] && ! grep -q "Bootstrapped 100%" /tmp/tor.log; then
  fail "tor has not finished bootstrapping (see /tmp/tor.log)"
fi

mkdir -p "$SessionDir"

# Whole URL, scheme and www removed, everything else non-alphanumeric becomes '_'.
slugify() {
  echo "$1" | sed -E 's|^https?://||; s|^www\.||; s|[^A-Za-z0-9]+|_|g; s|^_+||; s|_+$||' | cut -c1-80
}

nextIndex() {
  local n=0
  while [ -e "$(printf '%s/%s_%03d.pcap' "$SessionDir" "$1" "$n")" ]; do n=$((n + 1)); done
  echo "$n"
}

traceWebsite() {
  local url="$1" label idx pcap attempt
  label=$(slugify "$url")
  idx=$(nextIndex "$label")
  pcap=$(printf '%s/%s_%03d.pcap' "$SessionDir" "$label" "$idx")
  for attempt in $(seq 1 "$MaxAttempts"); do
    echo "[*] $label visit $idx attempt $attempt"
    if python3 "$SCRIPT_DIR/search.py" "$url" --tbb "$TBBPath" --pcap "$pcap" \
      --log "$SessionDir/visits.jsonl" --label "$label" --session "$Session" \
      --visit "$idx" --attempt "$attempt" --settle "$Settle" --iface "$Iface"; then
      return 0
    fi
    echo "[!] attempt $attempt failed" >&2
  done
  echo "[!] giving up on $label visit $idx after $MaxAttempts attempts" >&2
}

trap 'echo; echo "Interrupted."; exit 130' INT

for round in $(seq 1 "$Iterations"); do
  echo "== round $round of $Iterations"
  while IFS= read -r link; do
    traceWebsite "$link"
    sleep $((RANDOM % 6 + 3)) # random pause, 3 to 8 seconds
  done < <(shuf -e -- "$@")
done
echo "Done. Next: python3 $SCRIPT_DIR/convert.py --session $Session"
