#!/bin/bash
set -o pipefail

# Configuració
export PATH=$PATH:$HOME/go/bin

DO_ALIVE_CHECK=false  # Canvia a true si vols fer alive check

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
ORANGE='\033[38;5;208m'
BLUE='\033[0;34m'
NC='\033[0m'

TOTAL_STEPS=8

# --- INICI TEMPS ---
START_TIME=$(date +%s)

function show_progress() {
    local step=$1
    local msg=$2
    local percent=$((step * 100 / TOTAL_STEPS))
    local timestamp=$(date +"%H:%M %d/%m")
    echo -e "\n${BLUE}[Pas ${step}/${TOTAL_STEPS}]${NC} ${YELLOW}${msg}${NC} (${percent}%) ${timestamp}"
}

function check_error() {
    if [ $? -ne 0 ]; then
        echo -e "${RED}[!] Error crític en el pas anterior.${NC}"
    else
        echo -e "${GREEN}[OK] Pas completat.${NC}"
    fi
}

# ASCII art inicial
echo -e "${ORANGE}
░█▀█░▀█▀░▀█▀░█░█░░░█▀▄░█▀▀░█▀▀░█▀█░█▀█
░█░█░░█░░░█░░█▀█░░░█▀▄░█▀▀░█░░░█░█░█░█
░▀░▀░▀▀▀░░▀░░▀░▀░░░▀░▀░▀▀▀░▀▀▀░▀▀▀░▀░▀
${NC}"

# --- 0. Domini ---
read -p "Introdueix el domini (DOMINI.TLD): " DOMAIN
if [[ -z "$DOMAIN" ]]; then
  echo -e "${RED}[!] No s'ha introduït cap domini${NC}"
  exit 1
fi

SAFE_DOMAIN=$(echo "$DOMAIN" | tr '.' '_')
BASE_DIR="recon_${SAFE_DOMAIN}"
mkdir -p "$BASE_DIR"

# --- Fitxers principals ---
HOSTS_FILE="$BASE_DIR/hosts_${SAFE_DOMAIN}.txt"
HOSTS_IP="$BASE_DIR/hosts_ip_${SAFE_DOMAIN}.txt"
ENDPOINTS_CLEAN="$BASE_DIR/endpoints_clean_${SAFE_DOMAIN}.txt"

echo -e "${GREEN}[*] Recon Actiu per a: $DOMAIN${NC}"
echo -e "${GREEN}[*] Carpeta de treball: $BASE_DIR${NC}"

# --- 1. Subdominis vius ---
show_progress 1 "Enumerant subdominis vius..."
assetfinder --subs-only "$DOMAIN" \
| xargs -P 10 -I{} bash -c 'echo {} | httprobe' \
| anew "$HOSTS_FILE"
check_error

# --- 2. Resolució IPs ---
show_progress 2 "Resolent IPs dels subdominis..."
httpx -l "$HOSTS_FILE" -ip -silent -no-color \
| grep -oE '[0-9]{1,3}(\.[0-9]{1,3}){3}' \
| sort -nu -t . -k1,1 -k2,2 -k3,3 -k4,4 \
> "$HOSTS_IP"
check_error

# --- 3. Crawling endpoints ---
ENDPOINTS_RAW="$BASE_DIR/endpoints_raw_${SAFE_DOMAIN}.txt"
show_progress 3 "Crawling d'endpoints (Katana)..."
katana -list "$HOSTS_FILE" -d 3 -jc -silent -nc \
| grep -Ev '\.(png|jpg|jpeg|css|svg|woff|ico|map)$' \
| anew "$ENDPOINTS_RAW" > /dev/null 2>&1
check_error

# --- 4. Normalització ---
show_progress 4 "Normalitzant endpoints..."
sed -E 's/=[^&?]+/X/g; s/[0-9]{2,}/ID/g' "$ENDPOINTS_RAW" \
| sort -u > "$ENDPOINTS_CLEAN"

if [ "$DO_ALIVE_CHECK" = true ]; then
    show_progress 4 "Alive check activat..."
    gf alive "$ENDPOINTS_CLEAN" > "${ENDPOINTS_CLEAN}_alive"
    mv "${ENDPOINTS_CLEAN}_alive" "$ENDPOINTS_CLEAN"
fi
check_error

# --- 5. Classificació d'endpoints ---
show_progress 5 "Classificant endpoints..."
declare -A ENDPOINT_CATEGORIES=(
    [API]='/api|graphql|wp-json|rest|v[0-9]+/'
    [CMS]='/wp-json|contentdocument|sites/default|oembed/'
    [SEARCH]='/search|results|listing|filter'
    [JS]='.*\.js(\?|$)'
    [BACKEND]='\.(php|aspx|asp|jsp|jspx|do|action)(\?|$)'
    [PARAMS]='[\?&](id|file|path|url|redirect|next|return|dest)='
    [SENSITIVE]='/admin|login|auth|manage|panel|dashboard|backend|password'
)

for cat in "${!ENDPOINT_CATEGORIES[@]}"; do
    outfile="$BASE_DIR/endpoints_${SAFE_DOMAIN}_${cat,,}.txt"
    grep -Ei "${ENDPOINT_CATEGORIES[$cat]}" "$ENDPOINTS_CLEAN" > "$outfile" || true
done
check_error

# --- 6. GF per possibles vulnerabilitats ---
show_progress 6 "Aplicant patrons GF (possible vulnerabilitat)..."

GF_TEMPLATES=(xss sqli lfi ssrf ssti rce idor redirect)
PARAMS_FILE="$BASE_DIR/endpoints_${SAFE_DOMAIN}_params.txt"

for tpl in "${GF_TEMPLATES[@]}"; do
    outfile="$BASE_DIR/endpoints_${SAFE_DOMAIN}_${tpl}.txt"
    gf "$tpl" "$PARAMS_FILE" | sort -u > "$outfile" || true
done
check_error

# --- Fi del script ---
echo -e "\n${GREEN}[✓] Recon completat per a: $DOMAIN${NC}"
echo -e "${GREEN}[✓] Resultats desats a: $BASE_DIR${NC}"
echo -e "${YELLOW}Fitxer | Mida | Línies${NC}"

for f in "$BASE_DIR"/*; do
    size=$(stat -c%s "$f")
    lines=$(wc -l < "$f")
    echo -e "$(basename "$f") | $size bytes | $lines línies"
done

# --- TEMPS TOTAL ---
END_TIME=$(date +%s)
ELAPSED=$((END_TIME - START_TIME))
HOURS=$((ELAPSED / 3600))
MINUTES=$(((ELAPSED % 3600) / 60))
SECONDS=$((ELAPSED % 60))
echo -e "${ORANGE}\nTemps total d'execució: %02d:%02d:%02d (HH:MM:SS)${NC}" "$HOURS" "$MINUTES" "$SECONDS"
