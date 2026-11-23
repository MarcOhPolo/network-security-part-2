FROM debian:bookworm-slim

ARG TBB_VERSION=15.0.6
ARG GECKO_VERSION=v0.36.0
ARG TBB_SIGNING_FPR="EF6E286DDA85EA2A4BA7DE684E2C6E8793298290"

RUN apt-get update && apt-get install -y --no-install-recommends \
    tor tcpdump tshark libcap2-bin \
    xvfb xauth xz-utils gnupg dirmngr wget ca-certificates \
    python3 python3-pip python3-venv \
    libgtk-3-0 libdbus-glib-1-2 libx11-xcb1 libxt6 libasound2 \
 && rm -rf /var/lib/apt/lists/*

RUN wget -qO /tmp/gd.tar.gz \
      https://github.com/mozilla/geckodriver/releases/download/${GECKO_VERSION}/geckodriver-${GECKO_VERSION}-linux64.tar.gz \
 && tar -xzf /tmp/gd.tar.gz -C /usr/local/bin && rm /tmp/gd.tar.gz

RUN set -eux; cd /tmp; \
    base=https://archive.torproject.org/tor-package-archive/torbrowser/${TBB_VERSION}; \
    f=tor-browser-linux-x86_64-${TBB_VERSION}.tar.xz; \
    wget $base/$f $base/$f.asc; \
    gpg --auto-key-locate nodefault,wkd --locate-keys torbrowser@torproject.org; \
    gpg --fingerprint torbrowser@torproject.org | tr -d ' ' | grep -q "${TBB_SIGNING_FPR}"; \
    gpg --verify $f.asc $f; \
    mkdir -p /opt && tar -xJf $f -C /opt; \
    rm $f $f.asc

RUN useradd -m -s /bin/bash tbuser \
 && mkdir -p /home/tbuser/tor-data /work/traces \
 && chown -R tbuser:tbuser /home/tbuser /work /opt/tor-browser \
 && chmod 700 /home/tbuser/tor-data \
 && setcap cap_net_raw,cap_net_admin+eip /usr/bin/tcpdump

COPY requirements.lock /tmp/requirements.lock
RUN python3 -m venv /opt/venv \
 && /opt/venv/bin/pip install --no-cache-dir -r /tmp/requirements.lock

ENV PATH="/opt/venv/bin:$PATH" \
    TBB_PATH=/opt/tor-browser \
    TBB_VERSION=${TBB_VERSION}

USER tbuser
WORKDIR /work
