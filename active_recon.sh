#!/bin/bash
set -o pipefail

# Configuració
export PATH=$PATH:$HOME/go/bin

# --- CONFIGURACIÓ GENERAL ---
DO_ALIVE_CHECK=false  # Canvia a true si vols fer alive check
CLEAN_TEMP_FILES=true # Netejar fitxers temporals
VERSION="v1.0.0"      # Versió consolidada

# --- CARREGA DE LLIBRERIES ---
# Intentem carregar common_utils.sh si existeix
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMMON_UTILS="$SCRIPT_DIR/common_utils.sh"

if [ -f "$COMMON_UTILS" ]; then
    source "$COMMON_UTILS"
else
    echo "Error: No s'ha trobat common_utils.sh a $COMMON_UTILS"
    exit 1
fi

TOTAL_STEPS=7

# --- INICI TEMPS ---
START_TIME=$(date +%s)

# ASCII art inicial
echo -e "${ORANGE}
░█▀█░▀█▀░▀█▀░█░█░░░█▀▄░█▀▀░█▀▀░█▀█░█▀█
░█░█░░█░░░█░░█▀█░░░█▀▄░█▀▀░█░░░█░█░█░█
░▀░▀░▀▀▀░░▀░░▀░▀░░░▀░▀░▀▀▀░▀▀▀░▀▀▀░▀░▀
${NC}"
echo -e "${YELLOW}Versió: ${VERSION}${NC}"

# --- 0. Domini ---
read -p "Introdueix el domini (DOMINI.TLD): " DOMAIN
if [[ -z "$DOMAIN" ]]; then
  echo -e "${RED}[!] No s'ha introduït cap domini${NC}"
  exit 1
fi

SAFE_DOMAIN=$(echo "$DOMAIN" | tr '.' '_')
BASE_DIR="recon_${SAFE_DOMAIN}"
mkdir -p "$BASE_DIR"

# --- Estat del Recon ---
STATE_FILE="$BASE_DIR/.recon_state"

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

# --- Fitxers principals ---
HOSTS_FILE="$BASE_DIR/hosts_${SAFE_DOMAIN}.txt"
HOSTS_IP="$BASE_DIR/hosts_ip_${SAFE_DOMAIN}.txt"
ENDPOINTS_CLEAN="$BASE_DIR/endpoints_clean_${SAFE_DOMAIN}.txt"
ENDPOINTS_RAW="$BASE_DIR/endpoints_raw_${SAFE_DOMAIN}.txt"
ENDPOINTS_TMP="$BASE_DIR/endpoints_tmp_${SAFE_DOMAIN}.txt"

echo -e "${GREEN}[*] Recon Actiu per a: $DOMAIN${NC}"
echo -e "${GREEN}[*] Carpeta de treball: $BASE_DIR${NC}"

# --- 1. Subdominis vius ---
if [[ "$STEP1_SUBDOMAINS" != "done" ]]; then
show_progress 1 "Enumerant subdominis vius..."
assetfinder --subs-only "$DOMAIN" \
| xargs -P 10 -I{} bash -c 'echo {} | httprobe | sort -r | head -n 1' \
| anew "$HOSTS_FILE" \
| while read -r line; do
    echo -ne "\r\033[K${GREEN}[*] Subdomini trobat: ${line}${NC}"
done
check_error
echo ""
mark_done STEP1_SUBDOMAINS
fi

# --- 2. Resolució IPs ---
if [[ "$STEP2_IPS" != "done" ]]; then
show_progress 2 "Resolent IPs dels subdominis..."
httpx -l "$HOSTS_FILE" -ip -silent -no-color \
| grep -oE '[0-9]{1,3}(\.[0-9]{1,3}){3}' \
| sort -nu -t . -k1,1 -k2,2 -k3,3 -k4,4 \
> "$HOSTS_IP"
check_error
mark_done STEP2_IPS
fi

# --- 3. Crawling endpoints amb paral·lelisme i streaming ---
if [[ "$STEP3_CRAWL" != "done" ]]; then
show_progress 3 "Crawling d'endpoints (Katana, streaming)..."

# katana escriu en un fitxer temporal mentre es filtra en temps real
stdbuf -oL katana -list "$HOSTS_FILE" -d 3 -jc -silent -nc \
| grep -Ev '\.(png|jpg|jpeg|css|svg|woff|ico|map)$' \
| tee "$ENDPOINTS_TMP" > /dev/null &

KATANA_PID=$!

# Paral·lel: normalització de dades en temps real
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

# Un últim cop per no perdre dades pendents
[ -s "$ENDPOINTS_TMP" ] && cat "$ENDPOINTS_TMP" | anew "$ENDPOINTS_RAW" > /dev/null 2>&1
rm -f "$ENDPOINTS_TMP"

check_error
mark_done STEP3_CRAWL
fi

# --- 4. Normalització final ---
if [[ "$STEP4_NORMALIZE" != "done" ]]; then
show_progress 4 "Normalitzant endpoints..."
tr -cd '\11\12\15\40-\176' < "$ENDPOINTS_RAW" \
| sed -E 's/=[^&?]+/=X/g; s/[0-9]{2,}/ID/g' | sort -u > "$ENDPOINTS_CLEAN"

if [ "$DO_ALIVE_CHECK" = true ]; then
    show_progress 4 "Alive check activat..."
    gf alive "$ENDPOINTS_CLEAN" > "${ENDPOINTS_CLEAN}_alive"
    mv "${ENDPOINTS_CLEAN}_alive" "$ENDPOINTS_CLEAN"
fi
check_error
mark_done STEP4_NORMALIZE
fi

# --- 5. Classificació d'endpoints ---
if [[ "$STEP5_CLASSIFY" != "done" ]]; then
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
    
    if [ "$cat" == "JS" ]; then
        grep -aEi "${ENDPOINT_CATEGORIES[$cat]}" "$ENDPOINTS_CLEAN" \
        | awk '{ s=$0; n=gsub(/&/, "&", s); if (length($0) <= 250 && n <= 3) print $0 }' > "$outfile" || true
    else
        grep -aEi "${ENDPOINT_CATEGORIES[$cat]}" "$ENDPOINTS_CLEAN" > "$outfile" || true
    fi
    remove_if_empty "$outfile"
done
check_error
mark_done STEP5_CLASSIFY
fi

# --- 6. GF per possibles vulnerabilitats ---
if [[ "$STEP6_GF" != "done" ]]; then
show_progress 6 "Aplicant patrons GF (possible vulnerabilitat)..."

GF_TEMPLATES=(xss sqli lfi ssrf ssti rce idor redirect)
PARAMS_FILE="$BASE_DIR/endpoints_${SAFE_DOMAIN}_params.txt"

if [ -f "$PARAMS_FILE" ]; then
    for tpl in "${GF_TEMPLATES[@]}"; do
        outfile="$BASE_DIR/endpoints_${SAFE_DOMAIN}_${tpl}.txt"
        gf "$tpl" "$PARAMS_FILE" | sort -u > "$outfile" || true
        remove_if_empty "$outfile"
    done
else
    echo -e "${YELLOW}[*] No s'han trobat paràmetres per a l'anàlisi GF.${NC}"
fi
check_error
mark_done STEP6_GF
fi

# --- 7. Neteja de fitxers temporals ---
if [[ "$STEP7_CLEAN" != "done" && "$CLEAN_TEMP_FILES" = true ]]; then
    show_progress 7 "Netejant fitxers temporals..."
    rm -f "$BASE_DIR/endpoints_raw_${SAFE_DOMAIN}.txt"
    rm -f "$ENDPOINTS_CLEAN"
    echo -e "${GREEN}[✓] Fitxers temporals eliminats${NC}"
    mark_done STEP7_CLEAN
fi

# --- Fi del script ---
echo -e "\n${GREEN}[✓] Recon completat per a: $DOMAIN${NC}"
echo -e "${GREEN}[✓] Resultats desats a: $BASE_DIR${NC}"
echo -e "${YELLOW}Fitxer | Mida | Línies${NC}"

for f in "$BASE_DIR"/*; do
    lines=$(wc -l < "$f")
    if [ "$lines" -gt 0 ]; then
        size=$(stat -c%s "$f")
        echo -e "$(basename "$f") | $size bytes | $lines línies"
    fi
done

# --- TEMPS TOTAL ---
END_TIME=$(date +%s)
ELAPSED=$((END_TIME - START_TIME))
HOURS=$((ELAPSED / 3600))
MINUTES=$(((ELAPSED % 3600) / 60))
SECONDS=$((ELAPSED % 60))

printf "${ORANGE}\nTemps total d'execució: %02d:%02d:%02d (HH:MM:SS)${NC}\n" "$HOURS" "$MINUTES" "$SECONDS"