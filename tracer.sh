#!/bin/bash

if ! sudo -nv 2>/dev/null && sudo -v ; then
    exec sudo -E "$0" "$@"
fi
#[ "$UID" -eq 0 ] || { echo "This script must be run as root."; exit 1;}


showHelp() {
        echo "Execute the script like ./tracer.sh -g [path to geckodriver] -t [path to tor browser folder] -n [how many times per link] [links] "
}

TBBPath="UNDEF"
confirm=false
Iterations=1

while getopts "ht:g:n:" opt; do
  case "$opt" in
    h|\?)
      showHelp
      exit 0
      ;;
    t)  TBBPath="$OPTARG"
      ;;
    g)
        confirm=true
        export PATH="$PATH:$(dirname "$(readlink -f "$OPTARG")")"
      ;;
    n) Iterations="$OPTARG"
      ;;
  esac
done


if [[ "$TBBPath" == "UNDEF" ]]; then
        echo "Must pass tor browser path"
        exit 1
fi

if [[ "$confirm" == false ]]; then
        echo "Must pass geckodriver filepath"
        exit 1
fi

shift $((OPTIND - 1))


cleanUrl() {
        echo "$1" | sed -E 's|https?://||; s|^www\.||; s|\..*$||'
}

traceWebsite(){
        local url=$(cleanUrl "$1")
        mkdir -p "$url"
        local count=1
        while [ "$count" -le "$Iterations" ]; do

                echo "Iteration" "$count" "of" "$Iterations"
                local tcpPackets="$url"/"$(date +%s)".pcap
                echo "Fingerprinting" "$url"
                sudo tcpdump -i lo port 9050 -Z root -w "$tcpPackets" &
                local PID=$!
                python3 search.py "$1" "$TBBPath"
                kill -HUP "$PID"
                sudo chown "$USER":"$USER" "$tcpPackets"
                chmod +rw "$tcpPackets"
                count=$(($count + 1))

        done

}


if [ ! -d "torenv" ]; then
        echo "No python env install, creating and installing dependencies"

        python3 -m venv torenv
        source torenv/bin/activate
        pip install "selenium==4.9.1" tbselenium 
else
        source torenv/bin/activate
fi


for arg in "$@";do
        traceWebsite "$arg" 
done
