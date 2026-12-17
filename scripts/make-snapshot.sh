#!/usr/bin/env bash
# Produit le snapshot référentiel (referential.tar.gz) à partir d'une API HotsPatchNotes live.
# C'est un outil MAINTENEUR : il package héros/talents/patches + images pour que storm-codex soit
# autonome (les utilisateurs ne scrapent jamais). Lancé par la GitHub Action (cron) ou à la main.
#
# Usage : HPN_URL=http://localhost:5001 ./scripts/make-snapshot.sh [out_dir]
set -euo pipefail

HPN="${HPN_URL:-http://localhost:5001}"
OUT="${1:-./snapshot}"
if [ "$OUT" = "." ] || [ "$OUT" = "/" ]; then
  echo "Refusing to clean unsafe output directory: $OUT" >&2
  exit 1
fi
rm -rf "$OUT"
mkdir -p "$OUT/images/heroes" "$OUT/images/battlegrounds"

echo "→ heroes / battlegrounds / patches list"
curl -fsS --connect-timeout 10 --max-time 60 "$HPN/api/heroes"        > "$OUT/heroes.json"
curl -fsS --connect-timeout 10 --max-time 60 "$HPN/api/battlegrounds" > "$OUT/battlegrounds.json"
curl -fsS --connect-timeout 10 --max-time 60 "$HPN/api/patches?page=1&pageSize=500" > "$OUT/patches.json"

echo "→ détails héros (talents + attributeId) + détails patches"
python3 - "$HPN" "$OUT" <<'PY'
import json
import sys
import urllib.error
import urllib.request

hpn, out = sys.argv[1].rstrip("/"), sys.argv[2]
TIMEOUT_SECS = 30

def get_json(path):
    url = hpn + path
    try:
        with urllib.request.urlopen(url, timeout=TIMEOUT_SECS) as resp:
            return json.load(resp)
    except urllib.error.HTTPError as e:
        if e.code == 404:
            print(f"[warn] 404 Not Found: {url}", file=sys.stderr)
            return None
        print(f"[error] HTTP {e.code} fetching {url}: {e.reason}", file=sys.stderr)
        raise
    except Exception as e:
        print(f"[error] failed fetching {url}: {e}", file=sys.stderr)
        raise

with open(f"{out}/heroes.json", encoding="utf-8") as f:
    hero_list = json.load(f)

expected_heroes = [h.get("shortName") for h in hero_list if h.get("shortName")]
heroes = {}
for short in expected_heroes:
    detail = get_json(f"/api/heroes/{short}")
    if detail is not None:
        heroes[short] = detail

if expected_heroes and not heroes:
    print("[error] all hero detail fetches returned 404 or produced no details", file=sys.stderr)
    sys.exit(1)

with open(f"{out}/hero-details.json", "w", encoding="utf-8") as f:
    json.dump(heroes, f)

with open(f"{out}/patches.json", encoding="utf-8") as f:
    patch_items = json.load(f).get("items", [])

expected_patches = [it.get("internalId") for it in patch_items if it.get("internalId")]
details = {}
for iid in expected_patches:
    detail = get_json(f"/api/patches/{iid}")
    if detail is not None:
        details[iid] = detail

if expected_patches and not details:
    print("[error] all patch detail fetches returned 404 or produced no details", file=sys.stderr)
    sys.exit(1)

with open(f"{out}/patch-details.json", "w", encoding="utf-8") as f:
    json.dump(details, f)

print(f"  {len(heroes)} héros détaillés, {len(details)} patch details")
PY

echo "→ images (portraits + battlegrounds)"
python3 - "$HPN" "$OUT" <<'PY'
import json
import os
import shutil
import sys
import urllib.error
import urllib.request

hpn, out = sys.argv[1].rstrip("/"), sys.argv[2]
TIMEOUT_SECS = 30

def dl(path):
    if not path or not path.startswith("/images/"):
        return
    rel = path[len("/images/"):]
    dest = os.path.join(out, "images", rel)
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    url = hpn + path
    try:
        with urllib.request.urlopen(url, timeout=TIMEOUT_SECS) as resp, open(dest, "wb") as f:
            shutil.copyfileobj(resp, f)
    except urllib.error.HTTPError as e:
        if e.code == 404:
            print(f"[warn] 404 Not Found: {url}", file=sys.stderr)
            return
        print(f"[error] HTTP {e.code} downloading {url}: {e.reason}", file=sys.stderr)
        raise
    except Exception as e:
        print(f"[error] failed downloading {url}: {e}", file=sys.stderr)
        raise

with open(f"{out}/heroes.json", encoding="utf-8") as f:
    for h in json.load(f):
        dl(h.get("icon"))

with open(f"{out}/battlegrounds.json", encoding="utf-8") as f:
    for b in json.load(f):
        dl(b.get("imageUrl"))
PY

TARBALL="${OUT%/}.tar.gz"
tar -czf "$TARBALL" -C "$OUT" .
echo "✓ snapshot → $TARBALL ($(du -h "$TARBALL" | cut -f1))"
