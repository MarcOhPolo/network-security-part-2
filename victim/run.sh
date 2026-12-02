#!/bin/bash

if [ "$#" -le 0 ];then
  echo "Must pass a onion url"
  exit 1
fi

URLS=""
for url in $@; do
  URLS="$URLS $url"
done


docker build -t victim .

mkdir traces
chmod 777 traces

docker run --rm --cap-add=NET_RAW --cap-add=NET_ADMIN -v $(pwd)/traces:/work/traces victim:latest $URLS
