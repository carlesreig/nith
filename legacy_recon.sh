#!/bin/bash

set -o pipefail

export PATH=$PATH:$HOME/go/bin

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
ORANGE='\033[38;5;208m'
BLUE='\033[0;34m'
NC='\033[0m'

# Número de versió
VERSION="v0.1.1"

# flag per netejar fitxers temporals, per defecte true
CLEAN_TEMP_FILES=true
TOTAL_STEPS=7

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

echo -e "${ORANGE}
░█▀█░▀█▀░▀█▀░█░█░░░█░░░█▀▀░█▀▀░█▀█░█▀▀░█░█
░█░█░░█░░░█░░█▀█░░░█░░░█▀▀░█░█░█▀█░█░░░░█░
░▀░▀░▀▀▀░░▀░░▀░▀░░░▀▀▀░▀▀▀░▀▀▀░▀░▀░▀▀▀░░▀░
${NC}"
# Mostrar versió just a sota
echo -e "${YELLOW}Versió: ${VERSION}${NC}"

# --- 0. Domini ---
read -p "Introdueix el domini (format DOMINI.TLD): " DOMAIN
[[ -z "$DOMAIN" ]] && echo -e "${RED}[!] Domini buit${NC}" && exit 1

SAFE_DOMAIN=$(echo "$DOMAIN" | tr '.' '_')
BASE_DIR="recon_${SAFE_DOMAIN}"
mkdir -p "$BASE_DIR"

echo -e "${GREEN}[*] Recon Passiu i Legacy per: $DOMAIN${NC}"
echo -e "${GREEN}[*] Resultats a: $BASE_DIR${NC}"

# -----------------------------
# 1️⃣ Recol·lecció + filtratge inicial
# -----------------------------
show_progress 1 "Obtenint URLs (GAU filtrat + Wayback)..."

ASSET_BLACKLIST="png,jpg,jpeg,gif,svg,css,woff,woff2,ttf,eot,mp4,mp3,pdf,map,ico"

gau --blacklist $ASSET_BLACKLIST "$DOMAIN" \
| sort -u \
> "${BASE_DIR}/gau.txt"

waybackurls "$DOMAIN" \
| grep -Eiv "\.(png|jpg|jpeg|gif|svg|css|woff|woff2|ttf|eot|mp4|mp3|pdf|map|ico)(\?|$)" \
| sort -u \
> "${BASE_DIR}/wayback.txt"

cat "${BASE_DIR}/gau.txt" "${BASE_DIR}/wayback.txt" \
| sort -u \
> "${BASE_DIR}/wayback_raw.txt"

echo "    -> $(wc -l < "${BASE_DIR}/wayback_raw.txt") URLs després de filtratge inicial"
check_error

# -----------------------------
# 2️⃣ Deduplicació + normalització + priorització
# -----------------------------
show_progress 2 "Deduplicant, normalitzant i prioritzant URLs..."

grep -Eiv "\.(js|css|png|jpg|jpeg|gif|svg)(\?|$)" \
"${BASE_DIR}/wayback_raw.txt" \
> "${BASE_DIR}/no_assets.txt"

# Deduplicació per estructura de paràmetres
awk '{
    s=$0
    gsub(/=[^&]*/, "=X", s)
    if (!seen[s]++) print $0
}' "${BASE_DIR}/no_assets.txt" \
> "${BASE_DIR}/dedup_params.txt"

# Normalització final
awk '
{
    url=$0
    gsub(/=[^&]*/, "=X", url)
    gsub(/&+/,"&",url)
    gsub(/\?&/,"?",url)
    print url
}
' "${BASE_DIR}/dedup_params.txt" \
| sort -u \
> "${BASE_DIR}/normalized_urls.txt"

# URLs prioritàries (sobre normalitzades)
grep -E "\?|\.env|\.json|\.xml|config|admin|login|api|debug|test|dev|staging" \
"${BASE_DIR}/normalized_urls.txt" \
> "${BASE_DIR}/priority_urls.txt"

echo "    -> $(wc -l < "${BASE_DIR}/priority_urls.txt") URLs prioritàries"
check_error

# -----------------------------
# 3️⃣ JS Recon (Katana)
# -----------------------------
show_progress 3 "Analitzant JS (Katana)..."

katana -list "${BASE_DIR}/priority_urls.txt" -jc -d 2 -silent -nc \
| sort -u \
> "${BASE_DIR}/js_endpoints.txt" || true

echo "    -> $(wc -l < "${BASE_DIR}/js_endpoints.txt") endpoints JS"
check_error

# TODO comprovar si podem agilitar aquest procés amb paral·lel·lisme o filtres
# -----------------------------
# 4️⃣ Legacy Paths (FFUF optimitzat)
# -----------------------------
show_progress 4 "Bruteforce legacy (FFUF optimitzat)..."

WORDLIST="/usr/share/seclists/Discovery/Web-Content/raft-medium-directories.txt"

if [[ -f "$WORDLIST" ]]; then
    timeout 20m ffuf -u "https://$DOMAIN/FUZZ" \
    -w "$WORDLIST" \
    -mc 200,301 \
    -timeout 5 \
    -t 40 -s \
    -of json \
    -o "${BASE_DIR}/ffuf_legacy.json"

    jq -r '.results[].url' "${BASE_DIR}/ffuf_legacy.json" \
    | sort -u \
    > "${BASE_DIR}/legacy_paths.txt"
else
    touch "${BASE_DIR}/legacy_paths.txt"
fi
check_error


# -----------------------------
# 5️⃣ Unificació final
# -----------------------------
show_progress 5 "Unificant resultats finals..."

cat \
"${BASE_DIR}/priority_urls.txt" \
"${BASE_DIR}/js_endpoints.txt" \
"${BASE_DIR}/legacy_paths.txt" \
| sort -u \
> "${BASE_DIR}/all_endpoints.txt"

echo "    -> $(wc -l < "${BASE_DIR}/all_endpoints.txt") endpoints totals"
check_error

# -----------------------------
# 6️⃣ Liveness + tecnologies
# -----------------------------
show_progress 6 "Validant URLs vives..."

httpx -l "${BASE_DIR}/all_endpoints.txt" \
-silent -follow-redirects -json \
| jq -r 'if .final_url then .final_url else .url end' \
| sort -u \
> "${BASE_DIR}/alive_interesting.txt"
check_error

httpx -l "${BASE_DIR}/alive_interesting.txt" \
-tech-detect -x GET,POST,PUT,DELETE,PATCH,OPTIONS -silent \
> "${BASE_DIR}/tech_and_methods.txt"

# -----------------------------
# 7️⃣ GF patterns (sobre URLs vives)
# -----------------------------
show_progress 7 "Aplicant patrons GF sobre endpoints vius..."

GF_TEMPLATES=(xss sqli lfi ssrf ssti rce idor redirect)

for tpl in "${GF_TEMPLATES[@]}"; do
    gf "$tpl" "${BASE_DIR}/alive_interesting.txt" \
    | sort -u \
    > "${BASE_DIR}/${tpl}.txt" || true
done

echo
echo -e "${GREEN}================== RESUM ==================${NC}"
echo "Endpoints totals: $(wc -l < "${BASE_DIR}/all_endpoints.txt")"
echo "URLs vives: $(wc -l < "${BASE_DIR}/alive_interesting.txt")"
echo "GF XSS: $(wc -l < "${BASE_DIR}/xss.txt")"
echo "GF SQLi: $(wc -l < "${BASE_DIR}/sqli.txt")"
echo
echo -e "${GREEN}[✓] Recon Passiu / Legacy optimitzat completat!${NC}"
echo -e "${GREEN}[✓] Resultats desats a: $BASE_DIR${NC}"
echo -e "${YELLOW}Fitxer | Mida | Línies${NC}"
for f in "$BASE_DIR"/*; do
    size=$(stat -c%s "$f")            # mida en bytes
    lines=$(wc -l < "$f")             # número de línies
    echo -e "$(basename "$f") | $size bytes | $lines línies"
done

# -----------------------------
# 🧹 Neteja de fitxers temporals, raw
# -----------------------------
TEMP_FILES=(
    "gau.txt"
    "wayback.txt"
    "wayback_raw.txt"
    "no_assets.txt"
    "dedup_params.txt"
    "normalized_urls.txt"
    "ffuf_legacy.json"
)

echo -e "${YELLOW}[*] Netejant fitxers temporals...${NC}"

for f in "${TEMP_FILES[@]}"; do
    if [[ -f "${BASE_DIR}/$f" ]]; then
        rm -f "${BASE_DIR}/$f"
    fi
done

echo -e "${GREEN}[OK] Neteja completada${NC}"

# --- Fi del script ---
echo -e "\n${GREEN}[✓] Recon completat per a: $DOMAIN${NC}"
echo -e "${GREEN}[✓] Resultats desats a: $BASE_DIR${NC}"
echo -e "${YELLOW}Fitxer | Mida | Línies${NC}"

for f in "$BASE_DIR"/*; do
    lines=$(wc -l < "$f")
    # Mostrar només si té almenys 1 línia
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
