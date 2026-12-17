#!/usr/bin/env bash
# Régénère le snapshot référentiel depuis le HotsPatchNotes LOCAL (données accumulées, riches) et
# remplace l'asset `referential.tar.gz` de la Release consommée. Conçu pour tourner en cron sur
# le box (le soir). Aucune dépendance à `gh` : API GitHub via curl + PAT.
#
# Secret : crée ~/.snapshot-env avec une ligne `GH_TOKEN=<PAT contents:write sur le repo>`.
# (Le PAT n'apparaît jamais ici ; le script le lit depuis ce fichier.)
set -euo pipefail

REPO="${REPO:-matella/storm-codex-suite}"
TAG="${TAG:-}"                       # Vide = cible la release "latest" ; sinon tag explicite
HPN_URL="${HPN_URL:-http://localhost:5001}"
DIR="$(cd "$(dirname "$0")" && pwd)"

[ -f "$HOME/.snapshot-env" ] && . "$HOME/.snapshot-env"
: "${GH_TOKEN:?GH_TOKEN manquant — mets-le dans ~/.snapshot-env (PAT contents:write sur $REPO)}"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "[$(date -Iseconds)] génération du snapshot depuis $HPN_URL"
HPN_URL="$HPN_URL" "$DIR/make-snapshot.sh" "$WORK/snapshot" >/dev/null

api() { curl -fsSL --connect-timeout 10 --max-time 60 -H "Authorization: Bearer $GH_TOKEN" -H "Accept: application/vnd.github+json" "$@"; }

if [ -n "$TAG" ]; then
  REL="$(api "https://api.github.com/repos/$REPO/releases/tags/$TAG")"
else
  REL="$(api "https://api.github.com/repos/$REPO/releases/latest")"
fi
REL_ID="$(printf '%s' "$REL" | python3 -c "import sys,json;print(json.load(sys.stdin)['id'])")"
REL_TAG="$(printf '%s' "$REL" | python3 -c "import sys,json;print(json.load(sys.stdin)['tag_name'])")"
ASSET_ID="$(printf '%s' "$REL" | python3 -c "import sys,json;print(next((a['id'] for a in json.load(sys.stdin).get('assets',[]) if a['name']=='referential.tar.gz'),''))")"

# Remplace l'asset : supprime l'ancien (les noms doivent être uniques dans une Release) puis upload.
if [ -n "$ASSET_ID" ]; then
  api -X DELETE "https://api.github.com/repos/$REPO/releases/assets/$ASSET_ID" >/dev/null
fi
curl -fsSL --connect-timeout 10 --max-time 300 -H "Authorization: Bearer $GH_TOKEN" -H "Content-Type: application/gzip" \
  --data-binary @"$WORK/snapshot.tar.gz" \
  "https://uploads.github.com/repos/$REPO/releases/$REL_ID/assets?name=referential.tar.gz" >/dev/null

if [ -n "$TAG" ]; then
  api -X PATCH -H "Content-Type: application/json" -d '{"make_latest":"true"}' \
    "https://api.github.com/repos/$REPO/releases/$REL_ID" >/dev/null
fi

echo "[$(date -Iseconds)] ✓ snapshot publié → $REPO ($REL_TAG), $(du -h "$WORK/snapshot.tar.gz" | cut -f1)"
