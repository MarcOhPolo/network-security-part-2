docker compose build
docker compose up -d

To start Tor inside the client:
```bash
docker compose exec -d victim tor -f /etc/tor/torrc
```
You NEED to wait for tor to be bootstrapped. Repeat until 100%
```bash
docker compose exec victim grep Bootstrapped /tmp/tor.log | tail -1
```

To run:
```bash
-> % docker compose exec victim bash /work/scripts/tracer.sh -o /work/traces/day2 -n 50 \
  "URL-TO-WEBSITE"
```

```bash
tracer.sh -o OUTDIR [-n VISITS] [-t TBB_DIR] [-g GECKODRIVER] [-e VENV]
          [-s SESSION] [-w SETTLE_SECONDS] [-i IFACE] URL [URL ...]
```
- `-o` output directory is required!

To convert packets to table:
```bash
docker compose exec victim python3 /work/scripts/convert.py --traces-dir traces/ --session <session_name>
```
- Session name by default is the name of your output directory `-o`

To use the Notebooks:
```
python -m venv .venv
```
Activate the environment and install the dependencies
```
source .venv/bin/activate
python -m pip install --upgrade pip
pip install numpy pandas scikit-learn matplotlib torch ipykernel jupyterlab
```
Finally, launch Jupyter Lab
```
jupyter lab
```
