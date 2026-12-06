#!/usr/bin/env python3
"""Convert one session of pcaps into flat tables (standard library only; needs tshark).

Outputs, in traces/<session>/ (or --out):
  packets.csv  one row per TCP packet: visit_id,label,visit,time,direction,payload,frame_len
  summary.csv  one row per visit, for sanity checks

  time       seconds since the first TCP packet of that pcap
  direction  +1 = victim -> relay (up), -1 = relay -> victim (down)
  payload    TCP payload bytes (0 for pure ACKs; filter payload > 0 downstream if wanted)
  frame_len  frame length on the wire (includes the 14-byte Ethernet header)

All relay connections are merged into one trace. Relay IPs and ports are dropped on
purpose: the relay that carries a page changes between visits.

Run inside the container:
  docker compose exec victim python3 /work/scripts/convert.py --session test
"""
import argparse
import csv
import ipaddress
import json
import re
import subprocess
import sys
from collections import Counter
from pathlib import Path

FIELDS = ["frame.time_epoch", "ip.src", "ip.dst", "ipv6.src", "ipv6.dst", "tcp.len", "frame.len"]
NAME = re.compile(r"^(?P<label>.+)_(?P<visit>\d+)\.pcap$")
BUSY_PACKETS_PER_SECOND = 10   # a second with at least this many packets counts as "busy"
VICTIM_MIN_FRACTION = 0.99     # the victim IP must appear in at least this share of TCP packets


def read_pcap(path):
    """Return every frame as (time, src, dst, tcp_payload_or_None, frame_len)."""
    cmd = ["tshark", "-n", "-r", str(path), "-T", "fields", "-E", "separator=/t"]
    for field in FIELDS:
        cmd += ["-e", field]
    out = subprocess.run(cmd, capture_output=True, text=True)
    if out.returncode != 0:
        raise RuntimeError(f"tshark failed on {path.name}: {out.stderr.strip()[:200]}")
    frames = []
    for line in out.stdout.splitlines():
        cols = line.split("\t")
        cols += [""] * (len(FIELDS) - len(cols))
        t, s4, d4, s6, d6, tcp_len, frame_len = cols
        src = (s4 or s6).split(",")[0]
        dst = (d4 or d6).split(",")[0]
        payload = int(tcp_len.split(",")[0]) if tcp_len else None
        frames.append((float(t), src, dst, payload, int(frame_len)))
    return frames


def find_victim(tcp_frames, forced=None):
    """The victim is the one address that appears in (almost) every TCP packet."""
    if forced:
        return forced
    counts = Counter()
    for _, src, dst, _, _ in tcp_frames:
        counts[src] += 1
        counts[dst] += 1
    need = VICTIM_MIN_FRACTION * len(tcp_frames)
    candidates = [ip for ip, n in counts.items() if n >= need]
    if len(candidates) > 1:  # e.g. a capture with a single connection: prefer the private address
        private = [ip for ip in candidates if ipaddress.ip_address(ip).is_private]
        candidates = private or candidates
    if len(candidates) != 1:
        raise ValueError(f"cannot identify the victim IP (candidates: {candidates or 'none'}); use --victim-ip")
    return candidates[0]


def load_log(path):
    log = {}
    if path.exists():
        for line in path.read_text().splitlines():
            rec = json.loads(line)
            if rec.get("ok") and rec.get("pcap"):
                log[rec["pcap"]] = rec
    return log


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--session", required=True)
    ap.add_argument("--traces-dir", default="/work/traces")
    ap.add_argument("--out", help="output folder (default: the session folder)")
    ap.add_argument("--victim-ip", help="override the automatic victim IP detection")
    args = ap.parse_args()

    session = Path(args.traces_dir) / args.session
    out_dir = Path(args.out) if args.out else session
    if not session.is_dir():
        sys.exit(f"No such session folder: {session}")
    out_dir.mkdir(parents=True, exist_ok=True)
    log = load_log(session / "visits.jsonl")

    pcaps = []
    for path in session.glob("*.pcap"):
        match = NAME.match(path.name)
        if match and ".part" not in path.name:
            pcaps.append((match["label"], int(match["visit"]), path))
    if not pcaps:
        sys.exit(f"No finished pcaps in {session}")
    pcaps.sort(key=lambda p: (p[0], p[1]))

    warnings = []
    table = []
    with (out_dir / "packets.csv").open("w", newline="") as pf, \
         (out_dir / "summary.csv").open("w", newline="") as sf:
        pw = csv.writer(pf, lineterminator="\n")
        sw = csv.writer(sf, lineterminator="\n")
        pw.writerow(["visit_id", "label", "visit", "time", "direction", "payload", "frame_len"])
        sw.writerow(["visit_id", "label", "visit", "victim_ip", "frames", "tcp_packets",
                     "payload_packets", "up_packets", "down_packets", "up_payload_bytes",
                     "down_payload_bytes", "duration_s", "last_busy_s", "tail_quiet_s", "load_seconds"])

        for label, visit, path in pcaps:
            vid = path.stem
            try:
                frames = read_pcap(path)
                tcp = [f for f in frames if f[3] is not None]
                if not tcp:
                    raise ValueError("no TCP packets")
                victim = find_victim(tcp, args.victim_ip)
            except (RuntimeError, ValueError) as exc:
                warnings.append(f"{vid}: skipped ({exc})")
                continue

            logged = log.get(path.name, {})
            if logged.get("packets") is not None and logged["packets"] != len(frames):
                warnings.append(f"{vid}: pcap has {len(frames)} frames, the capture log says {logged['packets']}")

            t0 = tcp[0][0]
            up = down = up_bytes = down_bytes = with_payload = skipped = 0
            per_second = Counter()
            last_t = 0.0
            for t, src, dst, payload, frame_len in tcp:
                if src == victim:
                    direction = 1
                elif dst == victim:
                    direction = -1
                else:
                    skipped += 1
                    continue
                rel = t - t0
                last_t = rel
                per_second[int(rel)] += 1
                pw.writerow([vid, label, visit, f"{rel:.6f}", direction, payload, frame_len])
                if direction == 1:
                    up += 1
                    up_bytes += payload
                else:
                    down += 1
                    down_bytes += payload
                if payload > 0:
                    with_payload += 1
            if skipped:
                warnings.append(f"{vid}: {skipped} TCP packets did not involve {victim} and were dropped")

            busy = [s for s, c in per_second.items() if c >= BUSY_PACKETS_PER_SECOND]
            last_busy = max(busy) if busy else None
            tail = int(last_t) - last_busy if last_busy is not None else None
            sw.writerow([vid, label, visit, victim, len(frames), up + down, with_payload, up, down,
                         up_bytes, down_bytes, f"{last_t:.2f}", last_busy, tail,
                         logged.get("load_seconds", "")])
            table.append((vid, up + down, up, down, up_bytes, down_bytes, last_t, tail))

    print(f"{'visit':<22}{'packets':>8}{'up':>7}{'down':>7}{'up_B':>10}{'down_B':>11}{'dur_s':>8}{'tail_s':>8}")
    for vid, n, up, down, ub, db, dur, tail in table:
        print(f"{vid:<22}{n:>8}{up:>7}{down:>7}{ub:>10}{db:>11}{dur:>8.1f}{'' if tail is None else tail:>8}")
    for w in warnings:
        print("WARNING:", w, file=sys.stderr)
    print(f"\nWrote {out_dir / 'packets.csv'} and {out_dir / 'summary.csv'} ({len(table)} visits)")


if __name__ == "__main__":
    main()
