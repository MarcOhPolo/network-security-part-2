import argparse
import datetime as dt
import json
import re
import signal
import subprocess
import sys
import time
from pathlib import Path

from selenium.common.exceptions import WebDriverException
from tbselenium.tbdriver import TorBrowserDriver

TBB_PATH = "UNDEF"

VALID_MODES = ("ping-noise", "curl-noise", "cache", "cache-curl")

CACHE_DISABLED_PREFS = {
    "browser.cache.disk.enable": False,
    "browser.cache.memory.enable": False,
    "browser.cache.offline.enable": False,
    "network.http.use-cache": False,
    "media.cache_size": 0,
}

CACHE_ENABLED_PREFS = {
    "browser.cache.disk.enable": True,
    "browser.cache.memory.enable": True,
    "browser.cache.offline.enable": True,
    "network.http.use-cache": True,
}

BAD_TITLES = (
    "just a moment",
    "captcha",
    "access denied",
    "attention required",
    "403 forbidden",
    "service unavailable",
    "problem loading page",
)


def utcnow():
    return dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds")


def prefs_for_mode(mode: str) -> dict:
    if mode in ("cache", "cache-curl"):
        return CACHE_ENABLED_PREFS
    return CACHE_DISABLED_PREFS


class Capture:
    def __init__(self, path, iface):
        self.path, self.iface = Path(path), iface
        self.proc = None
        self.packets = None

    def start(self):
        self.proc = subprocess.Popen(
            ["tcpdump", "-n", "-U", "-i", self.iface, "-w", str(self.path)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            text=True,
        )
        for _ in range(20):
            line = self.proc.stderr.readline()
            if "listening on" in line:
                return
            if not line and self.proc.poll() is not None:
                raise RuntimeError("tcpdump exited at start (permissions? check cap_add and setcap)")
        raise RuntimeError("tcpdump never reported that it was listening")

    def stop(self):
        if self.proc is None:
            return self.packets
        proc, self.proc = self.proc, None
        proc.send_signal(signal.SIGINT)
        try:
            _, err = proc.communicate(timeout=15)
        except subprocess.TimeoutExpired:
            proc.kill()
            _, err = proc.communicate()
        match = re.search(r"(\d+) packets captured", err or "")
        self.packets = int(match.group(1)) if match else None
        return self.packets


def perform_search(search_url, args):
    """One monitored visit. Returns a log record; the pcap is kept only if rec['ok']."""
    final = Path(args.pcap)
    part = final.with_name(final.stem + ".part.pcap")
    cap = Capture(part, args.iface)
    driver = None
    cache_enabled = args.mode in ("cache", "cache-curl")
    rec = {
        "label": args.label or final.stem,
        "url": search_url,
        "start_utc": utcnow(),
        "mode": args.mode,
        "cache_enabled": cache_enabled,
        "ok": False,
    }
    t0 = time.time()

    print(f"[*] Launching Tor Browser (mode={args.mode}, cache={cache_enabled})...")
    try:
        driver = TorBrowserDriver(TBB_PATH, pref_dict=prefs_for_mode(args.mode))
        driver.set_page_load_timeout(args.timeout)
        time.sleep(args.warmup)
        cap.start()
        time.sleep(args.preload)
        print(f"[*] Navigating to: {search_url}")
        t_load = time.time()
        driver.load_url(search_url)
        rec["load_seconds"] = round(time.time() - t_load, 1)
        time.sleep(args.settle)
        title = driver.title
        rec["title"] = title
        if not title.strip() or any(bad in title.lower() for bad in BAD_TITLES):
            raise ValueError(f"error or CAPTCHA page (title: {title!r})")
        if args.expect and args.expect not in title:
            raise ValueError(f"unexpected page title: {title!r}")
        rec["packets"] = cap.stop()
        rec["ok"] = True
        print("[*] Search complete.")
    except (WebDriverException, ValueError, RuntimeError) as exc:
        msg = str(exc).splitlines()[0] if str(exc) else ""
        rec["error"] = f"{type(exc).__name__}: {msg}"
    finally:
        rec["packets"] = cap.stop()
        if driver is not None:
            try:
                driver.quit()
            except Exception:
                pass
    rec["seconds"] = round(time.time() - t0, 1)
    if part.exists():
        if rec["ok"]:
            part.rename(final)
            rec["pcap"] = final.name
            rec["pcap_bytes"] = final.stat().st_size
        else:
            part.unlink()
    return rec


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("url", nargs="?", default="https://check.torproject.org")
    ap.add_argument("tbb", help="Tor Browser folder (the one that contains Browser/)")
    ap.add_argument("--pcap", required=True, help="final pcap path")
    ap.add_argument("--log", help="append one JSON line per visit to this file")
    ap.add_argument("--label")
    ap.add_argument("--session")
    ap.add_argument("--visit", type=int)
    ap.add_argument("--attempt", type=int, default=1)
    ap.add_argument("--expect", help="substring the page title must contain")
    ap.add_argument("--iface", default="eth0", help="capture on the uplink, NOT lo")
    ap.add_argument("--warmup", type=float, default=3, help="seconds after browser start, before tcpdump")
    ap.add_argument("--preload", type=float, default=1.5, help="seconds of capture before the page is requested")
    ap.add_argument("--settle", type=float, default=10, help="fixed wait after the load event")
    ap.add_argument("--timeout", type=int, default=60, help="page load timeout")
    ap.add_argument(
        "--mode",
        choices=VALID_MODES,
        default="ping-noise",
        help="experiment variant: ping-noise | curl-noise | cache | cache-curl",
    )
    args = ap.parse_args()
    TBB_PATH = args.tbb

    try:
        rec = perform_search(args.url, args)
    except KeyboardInterrupt:
        sys.exit("interrupted")
    rec.update({"session": args.session, "visit": args.visit, "attempt": args.attempt})
    if args.log:
        with open(args.log, "a") as fh:
            fh.write(json.dumps(rec) + "\n")
    print(
        f"[{'ok' if rec['ok'] else 'FAILED'}] {rec['label']} ({rec['mode']}) in {rec['seconds']}s "
        f"title={rec.get('title')!r} {rec.get('error', '')}".rstrip(),
        flush=True,
    )
    sys.exit(0 if rec["ok"] else 1)
