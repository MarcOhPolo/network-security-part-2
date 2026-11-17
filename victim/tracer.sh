#!/bin/bash

showHelp() {
  echo "Execute the script like ./tracer.sh -g [path to geckodriver] -t [path to tor browser folder] -n [how many times per link] [links] "
}

TBBPath="UNDEF"
gecko=false
output="UNDEF"
sourcePath="UNDEF"
Iterations=1

while getopts "ht:g:n:o:e:" opt; do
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
  esac
done


if [[ "$TBBPath" == "UNDEF" ]]; then
  echo "Must pass tor browser path"
  exit 1
fi

if [[ "$gecko" == false ]]; then
  echo "Must pass geckodriver filepath"
  exit 1
fi
if [[ "$output" == "UNDEF" ]]; then
  echo "Must pass output directory"
  exit 1
fi

if [[ "$sourcePath" == "UNDEF" ]]; then
  echo "No python env install, creating and installing dependencies"

  python3 -m venv torenv
  source torenv/bin/activate
  pip install "selenium==4.9.1" tbselenium
else
  source "$sourcePath/bin/activate"
fi

shift $((OPTIND - 1))

cleanUrl() {
  echo "$1" | sed -E 's|https?://||; s|^www\.||; s|\..*$||'
}

traceWebsite(){
  local url=$(cleanUrl "$1")
  mkdir -p "$output/$url"
  local count=1
  while [ "$count" -le "$Iterations" ]; do

    echo "Iteration" "$count" "of" "$Iterations"
    local tcpPackets="$output/$url/$(date +%s).pcap"
    echo "Fingerprinting" "$url"
    tcpdump -i lo "port 9050 and (tcp[tcpflags] & tcp-push != 0)" -Z root -w "$tcpPackets" &
    local PID=$!
    python3 search.py "$1" "$TBBPath"
    kill -HUP "$PID"
    count=$(($count + 1))
    sleep 1

  done

}

for arg in "$@";do
  traceWebsite "$arg"
done
