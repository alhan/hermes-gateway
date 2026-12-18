#!/usr/bin/env python3
"""Hermes host'unda bağlantı QR'ı üretir — app'te "QR kodu ile ekle" okur.

Kullanım:
    python3 scripts/hermes-qr.py                 # hostname + tailscale IP + ~/.hermes/.env anahtarı
    python3 scripts/hermes-qr.py --name "Ev"     # profil adı
    python3 scripts/hermes-qr.py --url http://100.x.y.z:8642 --key ...   # elle

Gereksinim: `qrcode` (pip install qrcode) — yoksa payload yazdırılır.
Anahtar QR'ın içindedir; terminale yazdırılmaz.
"""
import argparse
import os
import socket
import subprocess
import sys
from pathlib import Path
from urllib.parse import quote

def tailnet_ip() -> str:
    try:
        out = subprocess.run(["tailscale", "ip", "-4"], capture_output=True, text=True, timeout=10)
        ip = out.stdout.strip().splitlines()[0] if out.returncode == 0 and out.stdout.strip() else ""
        if ip:
            return ip
    except (OSError, subprocess.SubprocessError):
        pass
    return ""

def env_key() -> str:
    key = os.environ.get("HERMES_API_KEY", "").strip()
    if key:
        return key
    home = Path(os.environ.get("HERMES_HOME") or (Path.home() / ".hermes"))
    try:
        for line in (home / ".env").read_text().splitlines():
            if line.startswith("API_SERVER_KEY="):
                return line.split("=", 1)[1].strip()
    except OSError:
        pass
    return ""

def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--name", default="")
    ap.add_argument("--url", default="")
    ap.add_argument("--key", default="")
    ap.add_argument("--png", default="")
    args = ap.parse_args()

    ip = tailnet_ip()
    url = args.url.strip() or (f"http://{ip}:8642" if ip else "")
    key = args.key.strip() or env_key()
    name = args.name.strip() or socket.gethostname().split(".")[0]

    if not url or not key:
        print("HATA: adres ve anahtar gerekli. tailscale yoksa --url/--key verin.", file=sys.stderr)
        return 2

    payload = (f"hermes://connect?name={quote(name, safe='')}"
               f"&url={quote(url, safe='')}&key={quote(key, safe='')}")

    print(f"profil : {name}")
    print(f"adres  : {url}")
    print("anahtar: QR içinde (yazdırılmadı)")
    print()
    try:
        import qrcode  # type: ignore
    except ImportError:
        print("qrcode modülü yok — `pip install qrcode` sonrası tekrar çalıştırın.", file=sys.stderr)
        return 3
    qr = qrcode.QRCode(border=1)
    qr.add_data(payload)
    qr.make(fit=True)
    if args.png:
        out = Path(args.png).expanduser()
        qr.make_image(fill_color="black", back_color="white").save(out)
        out.chmod(0o600)
        print(f"png   : {out} (0600) — profili ekledikten sonra sil")
        return 0
    qr.print_ascii(invert=True)
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
