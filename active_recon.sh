#!/usr/bin/env bash
set -euo pipefail

# ================= CONFIG =================
export PATH=$PATH:$HOME/go/bin
DO_ALIVE_CHECK=false
CLEAN_TEMP_FILES=true
VERSION="v0.2.0"

TOTAL_STEPS=7
START_TIME=$(date +%s)

# ================= COLORS =================
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
ORANGE='\033[38;5;208m'
BLUE='\033[0;34m'
NC='\033[0m'

# ================= HELPERS =================
show_progress() {
    local step=$1
    local msg=$2
    local percent=$((step * 100 / TOTAL_STEPS))
    local timestamp=$(date +"%H:%M %d/%m")
    echo -e "\n${BLUE}[Pas ${step}/${TOTAL_STEPS}]${NC} ${YELLOW}${msg}${NC} (${percent}%) ${timestamp}"
}

live_update() {
    local text="$1"
    printf "\r${GREEN}↳ %s${NC}   " "$text" >&2
}

check_error() {
    if [ $? -ne 0 ]; then
        echo -e "\n${RED}[!] Error crític en el pas anterior.${NC}"
        exit 1
    else
        echo -e "\n${GREEN}[OK] Pas completat.${NC}"
    fi
}

remove_if_empty() {
    [ -f "$1" ] && [ ! -s "$1" ] && rm -f "$1"
}

# ================= ASCII =================
echo -e "${ORANGE}
░█▀█░▀█▀░▀█▀░█░█░░░█▀▄░█▀▀░█▀▀░█▀█░█▀█
░█░█░░█░░░█░░█▀█░░░█▀▄░█▀▀░█░░░█░█░█░█
░▀░▀░▀▀▀░░▀░░▀░▀░░░▀░▀░▀▀▀░▀▀▀░▀▀▀░▀░▀
${NC}"
echo -e "${YELLOW}Versió: ${VERSION}${NC}"

# ================= DOMAIN =================
read -p "Introdueix el domini (DOMINI.TLD): " DOMAIN
[ -z "$DOMAIN" ] && echo -e "${RED}[!] Domini buit${NC}" && exit 1

SAFE_DOMAIN=$(echo "$DOMAIN" | tr '.' '_')
BASE_DIR="recon_${SAFE_DOMAIN}"
STATE_FILE="$BASE_DIR/.recon_state"

mkdir -p "$BASE_DIR"

# ================= STATE =================
init_state() {
cat <<EOF > "$STATE_FILE"
STEP1_SUBDOMAINS=pending
STEP2_IPS=pending
STEP3_CRAWL=pending
STEP4_NORMALIZE=pending
STEP5_CLASSIFY=pending
STEP6_GF=pending
STEP7_CLEAN=pending
EOF
}

load_state() { source "$STATE_FILE"; }
mark_done() { sed -i "s/^$1=.*/$1=done/" "$STATE_FILE"; }

if [ -f "$STATE_FILE" ]; then
    echo -e "${YELLOW}[!] Recon previ detectat per $DOMAIN${NC}"
    load_state
    echo -e "${GREEN}[*] Resume automàtic activat${NC}"
else
    echo -e "${GREEN}[*] Recon nou iniciat${NC}"
    init_state
    load_state
fi

# ================= FILES =================
HOSTS_FILE="$BASE_DIR/hosts_${SAFE_DOMAIN}.txt"
HOSTS_IP="$BASE_DIR/hosts_ip_${SAFE_DOMAIN}.txt"
ENDPOINTS_RAW="$BASE_DIR/endpoints_raw_${SAFE_DOMAIN}.txt"
ENDPOINTS_TMP="$BASE_DIR/endpoints_tmp_${SAFE_DOMAIN}.txt"
ENDPOINTS_CLEAN="$BASE_DIR/endpoints_clean_${SAFE_DOMAIN}.txt"

# ================= STEP 1 =================
if [[ "$STEP1_SUBDOMAINS" != "done" ]]; then
show_progress 1 "Enumerant subdominis vius..."

assetfinder --subs-only "$DOMAIN" | while read -r sub; do
    echo "$sub" | httprobe | while read -r live; do
        host=$(echo "$live" | sed -E 's#^https?://##')

        # Si ja tenim https, ignorem http
        if [[ "$live" =~ ^http:// ]] && grep -q "^https://$host$" "$HOSTS_FILE" 2>/dev/null; then
            continue
        fi

        # Si arriba https, elimina http anterior
        if [[ "$live" =~ ^https:// ]]; then
            sed -i "/^http:\/\/$host$/d" "$HOSTS_FILE" 2>/dev/null
        fi

        live_update "$live"
        echo "$live" | anew "$HOSTS_FILE" > /dev/null
    done
done

check_error
mark_done STEP1_SUBDOMAINS
fi

# ================= STEP 2 =================
if [[ "$STEP2_IPS" != "done" ]]; then
show_progress 2 "Resolent IPs..."

httpx -l "$HOSTS_FILE" -ip -silent -no-color | while read -r line; do
    ip=$(echo "$line" | grep -oE '[0-9]{1,3}(\.[0-9]{1,3}){3}' || true)
    [ -n "$ip" ] && live_update "$(echo "$ip" | head -n1)" && echo "$ip"
done | sort -nu > "$HOSTS_IP"

check_error
mark_done STEP2_IPS
fi

# ================= STEP 3 =================
if [[ "$STEP3_CRAWL" != "done" ]]; then
show_progress 3 "Crawling endpoints (Katana)..."

stdbuf -oL katana -list "$HOSTS_FILE" -d 3 -jc -silent -nc \
| grep -Ev '\.(png|jpg|jpeg|css|svg|woff|ico|map)$' \
| tee "$ENDPOINTS_TMP" > /dev/null &

KATANA_PID=$!

(
  while kill -0 $KATANA_PID 2>/dev/null || [ -s "$ENDPOINTS_TMP" ]; do
      if [ -s "$ENDPOINTS_TMP" ]; then
          cat "$ENDPOINTS_TMP" | anew "$ENDPOINTS_RAW" > /dev/null 2>&1
          > "$ENDPOINTS_TMP"
      fi
      sleep 0.5
  done
) &

wait $KATANA_PID
[ -s "$ENDPOINTS_TMP" ] && cat "$ENDPOINTS_TMP" | anew "$ENDPOINTS_RAW" > /dev/null 2>&1
rm -f "$ENDPOINTS_TMP"

check_error
mark_done STEP3_CRAWL
fi

# ================= STEP 4 =================
if [[ "$STEP4_NORMALIZE" != "done" ]]; then
show_progress 4 "Normalitzant endpoints..."

tr -cd '\11\12\15\40-\176' < "$ENDPOINTS_RAW" \
| sed -E 's/=[^&?]+/X/g; s/[0-9]{2,}/ID/g' \
| sort -u | tee "$ENDPOINTS_CLEAN" \
| tail -n 1 | while read -r l; do live_update "$l"; done

check_error
mark_done STEP4_NORMALIZE
fi

# ================= STEP 5 =================
if [[ "$STEP5_CLASSIFY" != "done" ]]; then
show_progress 5 "Classificant endpoints..."

declare -A ENDPOINT_CATEGORIES=(
[API]='/api|graphql|wp-json|rest|v[0-9]+/'
[CMS]='/wp-json|contentdocument|sites/default|oembed/'
[SEARCH]='/search|results|listing|filter'
[JS]='.*\.js(\?|$)'
[BACKEND]='\.(php|aspx|jsp|do)(\?|$)'
[PARAMS]='[\?&](id|file|url|redirect|next)='
[SENSITIVE]='/admin|login|auth|panel|dashboard'
)

for cat in "${!ENDPOINT_CATEGORIES[@]}"; do
    f="$BASE_DIR/endpoints_${SAFE_DOMAIN}_${cat,,}.txt"
    if [ "$cat" == "JS" ]; then
        grep -aEi "${ENDPOINT_CATEGORIES[$cat]}" "$ENDPOINTS_CLEAN" \
        | awk '{ s=$0; n=gsub(/&/, "&", s); if (length($0) <= 250 && n <= 3) print $0 }' > "$f" || true
    else
        grep -aEi "${ENDPOINT_CATEGORIES[$cat]}" "$ENDPOINTS_CLEAN" > "$f" || true
    fi
    remove_if_empty "$f"
    live_update "Categoria ${cat}"
done

check_error
mark_done STEP5_CLASSIFY
fi

# ================= STEP 6 =================
if [[ "$STEP6_GF" != "done" ]]; then
show_progress 6 "GF patterns..."

GF_TEMPLATES=(xss sqli lfi ssrf ssti rce idor redirect)
PARAMS_FILE="$BASE_DIR/endpoints_${SAFE_DOMAIN}_params.txt"

if [ -f "$PARAMS_FILE" ]; then
    for tpl in "${GF_TEMPLATES[@]}"; do
        out="$BASE_DIR/endpoints_${SAFE_DOMAIN}_${tpl}.txt"
        gf "$tpl" "$PARAMS_FILE" | sort -u > "$out" || true
        remove_if_empty "$out"
        live_update "GF $tpl"
    done
else
    live_update "No hi ha fitxer de params per GF patterns"
    sleep 0.5
fi

check_error
mark_done STEP6_GF
fi

# ================= STEP 7 =================
if [[ "$STEP7_CLEAN" != "done" && "$CLEAN_TEMP_FILES" = true ]]; then
show_progress 7 "Netejant temporals..."

if [ -f "$ENDPOINTS_RAW" ] || [ -f "$ENDPOINTS_CLEAN" ]; then
    rm -f "$ENDPOINTS_RAW" "$ENDPOINTS_CLEAN"
    live_update "Fitxers temporals eliminats"
else
    live_update "No hi ha fitxers temporals per eliminar"
    sleep 0.5
fi

check_error
mark_done STEP7_CLEAN
fi

# ================= END =================
END_TIME=$(date +%s)
ELAPSED=$((END_TIME - START_TIME))
printf "\n${ORANGE}Temps total: %02d:%02d:%02d${NC}\n" \
$((ELAPSED/3600)) $(((ELAPSED%3600)/60)) $((ELAPSED%60))

echo -e "${GREEN}[✓] Recon completat per a $DOMAIN${NC}"
