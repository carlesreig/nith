#!/bin/bash

# --- Demanar domini ---
read -p "Introdueix el domini (format DOMINI.TLD): " DOMAIN

# Validació bàsica
if [[ -z "$DOMAIN" ]]; then
  echo "[!] No s'ha introduït cap domini"
  exit 1
fi

# Normalitzar noms
SAFE_DOMAIN=$(echo "$DOMAIN" | tr '.' '_')

# --- Crear carpeta per domini ---
BASE_DIR="recon_${SAFE_DOMAIN}"
mkdir -p "$BASE_DIR"

# --- Fitxers (dins la carpeta) ---
HOSTS_FILE="$BASE_DIR/hosts_${SAFE_DOMAIN}.txt"
ENDPOINTS_RAW="$BASE_DIR/endpoints_raw_${SAFE_DOMAIN}.txt"
ENDPOINTS_CLEAN="$BASE_DIR/endpoints_clean_${SAFE_DOMAIN}.txt"
ENDPOINTS_BACKEND="$BASE_DIR/endpoints_${SAFE_DOMAIN}_backend.txt"
ENDPOINTS_PARAMS="$BASE_DIR/endpoints_${SAFE_DOMAIN}_params.txt"
ENDPOINTS_SENSITIVE="$BASE_DIR/endpoints_${SAFE_DOMAIN}_sensitive.txt"
ENDPOINTS_API="$BASE_DIR/endpoints_${SAFE_DOMAIN}_api.txt"
ENDPOINTS_CMS="$BASE_DIR/endpoints_${SAFE_DOMAIN}_cms.txt"
ENDPOINTS_SEARCH="$BASE_DIR/endpoints_${SAFE_DOMAIN}_search.txt"
ENDPOINTS_JS="$BASE_DIR/endpoints_${SAFE_DOMAIN}_js.txt"

echo "[*] Recon per a: $DOMAIN"
echo "[*] Carpeta de treball: $BASE_DIR"

# --- 1. Subdominis vius ---
assetfinder --subs-only "$DOMAIN" \
| httprobe \
| anew "$HOSTS_FILE"

# --- 2. Crawling d’endpoints ---
katana -list "$HOSTS_FILE" -d 3 -jc -silent \
| grep -Ev '\.(png|jpg|jpeg|css|svg|woff|ico|map)$' \
| anew "$ENDPOINTS_RAW"

# --- 3. Normalitzar endpoints ---
sed 's/=[^&]*/=X/g' "$ENDPOINTS_RAW" \
| sed -E 's/[0-9]{2,}/ID/g' \
| sort -u \
> "$ENDPOINTS_CLEAN"

# --- API Endpoints ---
grep -Ei '/(api|graphql|wp-json|rest|v[0-9]+)/' \
"$ENDPOINTS_CLEAN" \
> "$ENDPOINTS_API"

# --- CMS Endpoints ---
grep -Ei '/(wp-json|contentdocument|sites/default|oembed)/' \
"$ENDPOINTS_CLEAN" \
> "$ENDPOINTS_CMS"

# --- Search Endpoints ---
grep -Ei '/(search|results|listing|filter)' \
"$ENDPOINTS_CLEAN" \
> "$ENDPOINTS_SEARCH"

# --- JS Endpoints ---
grep -Ei '\.js(\?|$)' \
"$ENDPOINTS_CLEAN" \
> "$ENDPOINTS_JS"

# --- 4. Endpoints backend ---
grep -Ei '\.(php|aspx|asp|jsp|jspx|do|action)(\?|$)' \
"$ENDPOINTS_CLEAN" \
> "$ENDPOINTS_BACKEND"

# --- 5. Endpoints amb paràmetres interessants ---
grep -Ei '[\?&](id|file|path|url|redirect|next|return|dest)=' \
"$ENDPOINTS_CLEAN" \
> "$ENDPOINTS_PARAMS"

# --- 6. Endpoints sensibles ---
grep -Ei '/(admin|login|auth|manage|panel|dashboard|backend|password)/' \
"$ENDPOINTS_CLEAN" \
> "$ENDPOINTS_SENSITIVE"

echo "[✓] Recon completat per a $DOMAIN"
echo "[✓] Resultats desats a: $BASE_DIR"
ls -1 "$BASE_DIR"
