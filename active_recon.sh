#!/bin/bash

set -o pipefail

# Assegurar que les eines de Go estan al PATH
export PATH=$PATH:$HOME/go/bin

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
ORANGE='\033[38;5;208m'
BLUE='\033[0;34m'
NC='\033[0m'

TOTAL_STEPS=7

function show_progress() {
    local step=$1
    local msg=$2
    local percent=$((step * 100 / TOTAL_STEPS))
    echo -e "\n${BLUE}[Pas ${step}/${TOTAL_STEPS}]${NC} ${YELLOW}${msg}${NC} (${percent}%)"
}

function check_error() {
    if [ $? -ne 0 ]; then
        echo -e "${RED}[!] Error crític en el pas anterior.${NC}"
    else
        echo -e "${GREEN}[OK] Pas completat.${NC}"
    fi
}

# Mostrar ASCII art al iniciar el script
echo -e "${ORANGE}
░█▀█░▀█▀░▀█▀░█░█░░░█▀▄░█▀▀░█▀▀░█▀█░█▀█
░█░█░░█░░░█░░█▀█░░░█▀▄░█▀▀░█░░░█░█░█░█
░▀░▀░▀▀▀░░▀░░▀░▀░░░▀░▀░▀▀▀░▀▀▀░▀▀▀░▀░▀
${NC}"

# --- Demanar domini ---
read -p "Introdueix el domini (format DOMINI.TLD): " DOMAIN

# Validació bàsica
if [[ -z "$DOMAIN" ]]; then
  echo -e "${RED}[!] No s'ha introduït cap domini${NC}"
  exit 1
fi

# Normalitzar noms
SAFE_DOMAIN=$(echo "$DOMAIN" | tr '.' '_')

# --- Crear carpeta per domini ---
BASE_DIR="recon_${SAFE_DOMAIN}"
mkdir -p "$BASE_DIR"

# --- Fitxers (dins la carpeta) ---
HOSTS_FILE="$BASE_DIR/hosts_${SAFE_DOMAIN}.txt"
HOSTS_IP="$BASE_DIR/hosts_ip_${SAFE_DOMAIN}.txt"
ENDPOINTS_RAW="$BASE_DIR/endpoints_raw_${SAFE_DOMAIN}.txt"
ENDPOINTS_CLEAN="$BASE_DIR/endpoints_clean_${SAFE_DOMAIN}.txt"
ENDPOINTS_BACKEND="$BASE_DIR/endpoints_${SAFE_DOMAIN}_backend.txt"
ENDPOINTS_PARAMS="$BASE_DIR/endpoints_${SAFE_DOMAIN}_params.txt"
ENDPOINTS_SENSITIVE="$BASE_DIR/endpoints_${SAFE_DOMAIN}_sensitive.txt"
ENDPOINTS_API="$BASE_DIR/endpoints_${SAFE_DOMAIN}_api.txt"
ENDPOINTS_CMS="$BASE_DIR/endpoints_${SAFE_DOMAIN}_cms.txt"
ENDPOINTS_SEARCH="$BASE_DIR/endpoints_${SAFE_DOMAIN}_search.txt"
ENDPOINTS_JS="$BASE_DIR/endpoints_${SAFE_DOMAIN}_js.txt"

echo -e "${GREEN}[*] Recon Actiu per a: $DOMAIN${NC}"
echo -e "${GREEN}[*] Carpeta de treball: $BASE_DIR${NC}"

# --- 1. Subdominis vius ---
show_progress 1 "Enumerant subdominis vius (assetfinder + httprobe)..."
assetfinder --subs-only "$DOMAIN" \
| httprobe \
| anew "$HOSTS_FILE"
check_error

# --- 2. Enumeració d'IPs ---
show_progress 2 "Resolent IPs dels subdominis..."
httpx -l "$HOSTS_FILE" -ip -silent -no-color \
| grep -oE '[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}' \
| sort -u | sort -n -t . -k 1,1 -k 2,2 -k 3,3 -k 4,4 \
> "$HOSTS_IP"
check_error

# --- 3. Crawling d’endpoints ---
show_progress 3 "Fent crawling d'endpoints (Katana)..."
katana -list "$HOSTS_FILE" -d 3 -jc -silent -nc \
| grep -Ev '\.(png|jpg|jpeg|css|svg|woff|ico|map)$' \
| anew "$ENDPOINTS_RAW"
check_error

# --- 4. Normalitzar endpoints ---
show_progress 4 "Normalitzant i classificant endpoints..."
sed 's/=[^&]*/=X/g' "$ENDPOINTS_RAW" \
| sed -E 's/[0-9]{2,}/ID/g' \
| sort -u \
> "$ENDPOINTS_CLEAN"
check_error

# --- API Endpoints ---
grep -Ei '/(api|graphql|wp-json|rest|v[0-9]+)/' \
"$ENDPOINTS_CLEAN" \
> "$ENDPOINTS_API" || [ $? -eq 1 ]

# --- CMS Endpoints ---
grep -Ei '/(wp-json|contentdocument|sites/default|oembed)/' \
"$ENDPOINTS_CLEAN" \
> "$ENDPOINTS_CMS" || [ $? -eq 1 ]

# --- Search Endpoints ---
grep -Ei '/(search|results|listing|filter)' \
"$ENDPOINTS_CLEAN" \
> "$ENDPOINTS_SEARCH" || [ $? -eq 1 ]

# --- JS Endpoints ---
grep -Ei '\.js(\?|$)' \
"$ENDPOINTS_CLEAN" \
> "$ENDPOINTS_JS" || [ $? -eq 1 ]

# --- 5. Endpoints backend ---
show_progress 5 "Filtrant endpoints de backend..."
grep -Ei '\.(php|aspx|asp|jsp|jspx|do|action)(\?|$)' \
"$ENDPOINTS_CLEAN" \
> "$ENDPOINTS_BACKEND" || [ $? -eq 1 ]
check_error

# --- 6. Endpoints amb paràmetres interessants ---
show_progress 6 "Buscant paràmetres interessants..."
grep -Ei '[\?&](id|file|path|url|redirect|next|return|dest)=' \
"$ENDPOINTS_CLEAN" \
> "$ENDPOINTS_PARAMS" || [ $? -eq 1 ]
check_error

# --- 7. Endpoints sensibles ---
show_progress 7 "Identificant endpoints sensibles..."
grep -Ei '/(admin|login|auth|manage|panel|dashboard|backend|password)/' \
"$ENDPOINTS_CLEAN" \
> "$ENDPOINTS_SENSITIVE" || [ $? -eq 1 ]
check_error

echo -e "\n${GREEN}[✓] Recon completat per a $DOMAIN${NC}"
echo -e "${GREEN}[✓] Resultats desats a: $BASE_DIR${NC}"
ls -1 "$BASE_DIR"
