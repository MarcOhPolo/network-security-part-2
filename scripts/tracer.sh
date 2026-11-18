#!/bin/bash

# CHANGED: there is no screen in the container, so re-run under a virtual display
# (same size as capture.py). search.py no longer uses --headless.
if [ -z "${DISPLAY:-}" ]; then
  exec xvfb-run -a -s "-screen 0 1280x1024x24" bash "$0" "$@"
fi

showHelp() {
  # CHANGED: help text lists the new options
  cat <<'EOF'
Usage: ./tracer.sh -o OUTDIR [-n VISITS] [-t TBB_DIR] [-g GECKODRIVER] [-e VENV]
                   [-s SESSION] [-w SETTLE_SECONDS] [-i IFACE] [-O] URL [URL ...]
  -o  output folder = one session; pcaps and visits.jsonl are written here (required)
  -n  visits per URL to collect in this run, appended to what exists (default 1)
  -t  Tor Browser folder (default: $TBB_PATH)
  -g  path to geckodriver (default: the one on PATH)
  -e  python venv to activate (default: the current environment if it has tbselenium)
  -s  session name for the log (default: name of OUTDIR)
  -w  settle time after page load in seconds (default 10)
  -i  capture interface (default eth0; never lo)
  -O  allow .onion URLs (only for an onion service you run yourself)
EOF
}

TBBPath="${TBB_PATH:-UNDEF}"   # CHANGED: defaults to the image's TBB_PATH
gecko=false
output="UNDEF"
sourcePath="UNDEF"
Iterations=1
Session=""        # CHANGED: new options below
Settle=10
Iface=eth0
AllowOnion=false
MaxAttempts=3

while getopts "ht:g:n:o:e:s:w:i:O" opt; do   # CHANGED: added s w i O
  case "$opt" in
    h|\?)
      showHelp
      exit 0
      ;;
    t)  TBBPath="$OPTARG"
      ;;
    g)
      gecko=true
      export PATH="$PATH:$(dirname "$(readlink -f "$OPTARG")")"
      ;;
    n) Iterations="$OPTARG"
      ;;
    o)
      output="$OPTARG"
      if [ ! -d "$output" ]; then
        mkdir -p "$output"
      fi
      ;;
    e)  sourcePath="$OPTARG"
      ;;
    s) Session="$OPTARG" ;;
    w) Settle="$OPTARG" ;;
    i) Iface="$OPTARG" ;;
    O) AllowOnion=true ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"   # CHANGED: find search.py next to this script, not in the cwd
fail() { echo "ERROR: $*" >&2; exit 1; }

if [[ "$TBBPath" == "UNDEF" ]]; then
  echo "Must pass tor browser path"
  exit 1
fi
[ -x "$TBBPath/Browser/firefox" ] || fail "Tor Browser not found at '$TBBPath'"   # CHANGED: check it really is there

# CHANGED: -g is only needed when geckodriver is not already on PATH (it is in the container)
if [[ "$gecko" == false ]] && ! command -v geckodriver >/dev/null; then
  echo "Must pass geckodriver filepath"
  exit 1
fi
if [[ "$output" == "UNDEF" ]]; then
  echo "Must pass output directory"
  exit 1
fi
[ -n "$Session" ] || Session="$(basename "$(readlink -f "$output")")"

# CHANGED: the old branch created a venv with selenium==4.9.1, which we have not tested with
# tbselenium 0.9.0. The container already has the pinned environment; only build one if needed.
if [[ "$sourcePath" != "UNDEF" ]]; then
  source "$sourcePath/bin/activate"
elif python3 -c "import tbselenium" 2>/dev/null; then
  :
else
  echo "No python env installed, creating and installing dependencies"
  python3 -m venv torenv
  source torenv/bin/activate
  if [ -f "$SCRIPT_DIR/requirements.lock" ]; then
    pip install -r "$SCRIPT_DIR/requirements.lock"
  else
    pip install "selenium>=4.10,<4.40" tbselenium
  fi
fi

shift $((OPTIND - 1))
[ "$#" -ge 1 ] || fail "pass at least one URL (see -h)"

# CHANGED: preflight checks, so a missing tor shows up as one clear error and not as every visit failing
command -v tcpdump >/dev/null || fail "tcpdump not found"
(exec 3<>/dev/tcp/127.0.0.1/9050) 2>/dev/null || fail "nothing is listening on the Tor SOCKS port 9050; start tor first"
if [ -f /tmp/tor.log ] && ! grep -q "Bootstrapped 100%" /tmp/tor.log; then
  fail "tor has not finished bootstrapping (see /tmp/tor.log)"
fi

# CHANGED: third-party onion services are out of scope for the assignment
if [ "$AllowOnion" = false ]; then
  for u in "$@"; do
    if [[ "$u" == *.onion* ]]; then
      fail "refusing $u: .onion URLs are not allowed (third-party onion services are out of scope). Use -O only for your own service."
    fi
  done
fi

# CHANGED: the old cleanUrl cut everything after the first dot, so every en.wikipedia.org/... page
# (or every page of one onion address) got the same label. Keep the whole URL instead.
cleanUrl() {
  echo "$1" | sed -E 's|^https?://||; s|^www\.||; s|[^A-Za-z0-9]+|_|g; s|^_+||; s|_+$||' | cut -c1-80
}

# CHANGED: next free visit number for a label (so repeated runs append)
nextIndex() {
  local n=0
  while [ -e "$(printf '%s/%s_%03d.pcap' "$output" "$1" "$n")" ]; do n=$((n + 1)); done
  echo "$n"
}

traceWebsite(){
  local url label idx tcpPackets attempt
  url="$1"
  label=$(cleanUrl "$url")
  idx=$(nextIndex "$label")
  # CHANGED: flat <label>_<NNN>.pcap (no per-site folders, no timestamp names) so convert.py can read it
  tcpPackets=$(printf '%s/%s_%03d.pcap' "$output" "$label" "$idx")
  # CHANGED: tcpdump on lo is gone. search.py captures on the uplink (eth0) after the browser is up.
  # CHANGED: a failed visit (exit code != 0) is retried; its pcap is never kept.
  for attempt in $(seq 1 "$MaxAttempts"); do
    echo "Fingerprinting" "$label" "visit" "$idx" "attempt" "$attempt"
    if python3 "$SCRIPT_DIR/search.py" "$url" "$TBBPath" --pcap "$tcpPackets" \
         --log "$output/visits.jsonl" --label "$label" --session "$Session" \
         --visit "$idx" --attempt "$attempt" --settle "$Settle" --iface "$Iface"; then
      return 0
    fi
    echo "[!] attempt $attempt failed" >&2
  done
  echo "[!] giving up on $label visit $idx after $MaxAttempts attempts" >&2
}

trap 'echo; echo "Interrupted."; exit 130' INT

# CHANGED: rounds are interleaved and shuffled (every URL once per round, random order, random pause)
# so slow changes in network conditions do not line up with the labels.
for count in $(seq 1 "$Iterations"); do
  echo "Iteration" "$count" "of" "$Iterations"
  while IFS= read -r link; do
    traceWebsite "$link"
    sleep $((RANDOM % 6 + 3))   # random pause, 3 to 8 seconds
  done < <(shuf -e -- "$@")
done

out_abs="$(readlink -f "$output")"
echo "Done. Next: python3 $SCRIPT_DIR/convert.py --traces-dir $(dirname "$out_abs") --session $(basename "$out_abs")"
