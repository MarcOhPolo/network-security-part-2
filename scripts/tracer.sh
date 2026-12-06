#!/bin/bash

if [ -z "${DISPLAY:-}" ]; then
  exec xvfb-run -a -s "-screen 0 1280x1024x24" bash "$0" "$@"
fi

NOISE_HOSTS=(
  "www.google.com"
  "en.wikipedia.org"
  "wiki.archlinux.org"
  "archive.org"
  "cloudflare.com"
  "github.com"
)

NOISE_URLS=(
  "https://www.google.com"
  "https://en.wikipedia.org/wiki/Main_Page"
  "https://wiki.archlinux.org/"
  "https://archive.org/"
  "https://www.cloudflare.com/"
  "https://github.com/"
)

NOISE_PID=""

stopNoise() {
  if [ -n "${NOISE_PID:-}" ] && kill -0 "$NOISE_PID" 2>/dev/null; then
    kill "$NOISE_PID" 2>/dev/null || true
    wait "$NOISE_PID" 2>/dev/null || true
  fi
  NOISE_PID=""
}

cleanup() {
  stopNoise
}

trap 'cleanup; echo; echo "Interrupted."; exit 130' INT TERM
trap 'cleanup' EXIT

startNoiseLoop() {
  local kind="$1"
  local interval="${2:-2}"

  stopNoise

  if [ "$kind" = "ping" ]; then
    (
      while true; do
        host="${NOISE_HOSTS[$((RANDOM % ${#NOISE_HOSTS[@]}))]}"
        ping -c 1 -W 2 "$host" >/dev/null 2>&1 || true
        sleep "$interval"
      done
    ) &
    NOISE_PID=$!
    echo "[*] Started continuous ping noise (PID=$NOISE_PID, every ${interval}s)"
  elif [ "$kind" = "curl" ]; then
    (
      while true; do
        url="${NOISE_URLS[$((RANDOM % ${#NOISE_URLS[@]}))]}"
        curl -sL --max-time 8 -A "Mozilla/5.0" "$url" -o /dev/null 2>/dev/null || true
        sleep "$interval"
      done
    ) &
    NOISE_PID=$!
    echo "[*] Started continuous curl noise (PID=$NOISE_PID, every ${interval}s)"
  fi
}

showHelp() {
  cat <<'EOF'
Usage: ./tracer.sh -o OUTDIR [-m MODE] [-n VISITS] [-t TBB_DIR] [-g GECKODRIVER]
                   [-e VENV] [-s SESSION] [-w SETTLE_SECONDS] [-i IFACE]
                   [-r NOISE_INTERVAL] URL [URL ...]
  -o  output folder = one session; pcaps and visits.jsonl are written here (required)
  -m  mode: ping-noise | curl-noise | cache | cache-curl (default: ping-noise)
  -n  visits per URL to collect in this run, appended to what exists (default 1)
  -t  Tor Browser folder (default: $TBB_PATH)
  -g  path to geckodriver (default: the one on PATH)
  -e  python venv to activate (default: the current environment if it has tbselenium)
  -s  session name for the log (default: name of OUTDIR)
  -w  settle time after page load in seconds (default 10)
  -i  capture interface (default eth0; never lo)
  -r  seconds between background ping/curl requests (default 2)
EOF
}

TBBPath="${TBB_PATH:-UNDEF}"
gecko=false
output="UNDEF"
sourcePath="UNDEF"
Iterations=1
Session=""
Settle=10
Iface=eth0
MaxAttempts=3
Mode="ping-noise"
NoiseInterval=2

while getopts "ht:g:n:o:e:s:w:i:m:r:" opt; do
  case "$opt" in
  h | \?)
    showHelp
    exit 0
    ;;
  t) TBBPath="$OPTARG" ;;
  g)
    gecko=true
    export PATH="$PATH:$(dirname "$(readlink -f "$OPTARG")")"
    ;;
  n) Iterations="$OPTARG" ;;
  o)
    output="$OPTARG"
    if [ ! -d "$output" ]; then
      mkdir -p "$output"
    fi
    ;;
  e) sourcePath="$OPTARG" ;;
  s) Session="$OPTARG" ;;
  w) Settle="$OPTARG" ;;
  i) Iface="$OPTARG" ;;
  m) Mode="$OPTARG" ;;
  r) NoiseInterval="$OPTARG" ;;
  esac
done

case "$Mode" in
ping-noise | curl-noise | cache | cache-curl) ;;
*)
  echo "ERROR: invalid mode '$Mode' (use: ping-noise, curl-noise, cache, cache-curl)" >&2
  exit 1
  ;;
esac

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
fail() {
  echo "ERROR: $*" >&2
  exit 1
}

if [[ "$TBBPath" == "UNDEF" ]]; then
  echo "Must pass tor browser path"
  exit 1
fi
[ -x "$TBBPath/Browser/firefox" ] || fail "Tor Browser not found at '$TBBPath'"

if [[ "$gecko" == false ]] && ! command -v geckodriver >/dev/null; then
  echo "Must pass geckodriver filepath"
  exit 1
fi
if [[ "$output" == "UNDEF" ]]; then
  echo "Must pass output directory"
  exit 1
fi
[ -n "$Session" ] || Session="$(basename "$(readlink -f "$output")")"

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

command -v tcpdump >/dev/null || fail "tcpdump not found"
if [[ "$Mode" == "curl-noise" || "$Mode" == "cache-curl" ]]; then
  command -v curl >/dev/null || fail "curl not found"
fi
if [[ "$Mode" == "ping-noise" ]]; then
  command -v ping >/dev/null || fail "ping not found"
fi
(exec 3<>/dev/tcp/127.0.0.1/9050) 2>/dev/null || fail "nothing is listening on the Tor SOCKS port 9050; start tor first"
if [ -f /tmp/tor.log ] && ! grep -q "Bootstrapped 100%" /tmp/tor.log; then
  fail "tor has not finished bootstrapping (see /tmp/tor.log)"
fi

cleanUrl() {
  echo "$1" | sed -E 's|^https?://||; s|^www\.||; s|[^A-Za-z0-9]+|_|g; s|^_+||; s|_+$||' | cut -c1-80
}

nextIndex() {
  local n=0
  while [ -e "$(printf '%s/%s_%03d.pcap' "$output" "$1" "$n")" ]; do n=$((n + 1)); done
  echo "$n"
}

traceWebsite() {
  local url label idx tcpPackets attempt
  url="$1"
  label=$(cleanUrl "$url")
  idx=$(nextIndex "$label")
  tcpPackets=$(printf '%s/%s_%03d.pcap' "$output" "$label" "$idx")
  for attempt in $(seq 1 "$MaxAttempts"); do
    echo "Fingerprinting" "$label" "mode" "$Mode" "visit" "$idx" "attempt" "$attempt"
    if python3 "$SCRIPT_DIR/search.py" "$url" "$TBBPath" --pcap "$tcpPackets" \
      --log "$output/visits.jsonl" --label "$label" --session "$Session" \
      --visit "$idx" --attempt "$attempt" --settle "$Settle" --iface "$Iface" \
      --mode "$Mode"; then
      return 0
    fi
    echo "[!] attempt $attempt failed" >&2
  done
  echo "[!] giving up on $label visit $idx after $MaxAttempts attempts" >&2
}

case "$Mode" in
ping-noise) startNoiseLoop "ping" "$NoiseInterval" ;;
curl-noise | cache-curl) startNoiseLoop "curl" "$NoiseInterval" ;;
cache) echo "[*] Cache enabled, no background noise" ;;
esac

for count in $(seq 1 "$Iterations"); do
  echo "Iteration" "$count" "of" "$Iterations"
  while IFS= read -r link; do
    traceWebsite "$link"
    sleep $((RANDOM % 6 + 3))
  done < <(shuf -e -- "$@")
done

out_abs="$(readlink -f "$output")"
echo "Done. Next: python3 $SCRIPT_DIR/convert.py --traces-dir $(dirname "$out_abs") --session $(basename "$out_abs")"
