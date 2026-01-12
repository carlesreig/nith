#!/bin/bash

set -o pipefail

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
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

# Mostrar ASCII art
cat << "EOF"
${BLUE}
░█▀█░▀█▀░▀█▀░█░█
░█░█░░█░░░█░░█▀█
░▀░▀░▀▀▀░░▀░░▀░▀
${NC}
EOF

# ---------------------------------------------------------
# Unified Passive & Legacy Recon
# Combines Wayback, GAU, Katana (passive), FFUF (legacy), and GF
# ---------------------------------------------------------

# --- Demanar domini ---
read -p "Introdueix el domini (format DOMINI.TLD): " DOMAIN

if [[ -z "$DOMAIN" ]]; then
  echo -e "${RED}[!] Domini buit${NC}"
  exit 1
fi

# Normalització del nom de carpeta (coincident amb active_recon.sh: '.' -> '_')
SAFE_DOMAIN=$(echo "$DOMAIN" | tr '.' '_')
BASE_DIR="recon_${SAFE_DOMAIN}"
PASSIVE_DIR="${BASE_DIR}/passive"
GF_DIR="${PASSIVE_DIR}/gf"

mkdir -p "$GF_DIR"

echo -e "${GREEN}[*] Recon Passiu i Legacy per: $DOMAIN${NC}"
echo -e "${GREEN}[*] Resultats a: $PASSIVE_DIR${NC}"
echo

# -----------------------------
# 1️⃣ Recol·lecció d'URLs (Wayback + GAU)
# -----------------------------
show_progress 1 "Obtenint URLs històriques (Wayback + GAU)..."

# Utilitzem fitxers temporals o directament al raw
{
  waybackurls "$DOMAIN" 2>/dev/null
  gau "$DOMAIN" 2>/dev/null
} | sort -u > "${PASSIVE_DIR}/wayback_raw.txt"
check_error

echo "    -> $(wc -l < "${PASSIVE_DIR}/wayback_raw.txt") URLs totals (raw)"

# -----------------------------
# 2️⃣ JS Recon (sobre històric)
# -----------------------------
show_progress 2 "Analitzant fitxers JS (Katana)..."

# Katana busca nous endpoints dins dels JS trobats a l'històric
katana -list "${PASSIVE_DIR}/wayback_raw.txt" -js -d 2 -silent \
| sort -u \
> "${PASSIVE_DIR}/js_endpoints.txt"
check_error

echo "    -> $(wc -l < "${PASSIVE_DIR}/js_endpoints.txt") nous endpoints via JS"

# -----------------------------
# 3️⃣ Legacy Paths Bruteforce
# -----------------------------
show_progress 3 "Bruteforce de rutes legacy (FFUF)..."

WORDLIST="/usr/share/seclists/Discovery/Web-Content/raft-large-directories.txt"

if [[ -f "$WORDLIST" ]]; then
    ffuf -u "https://$DOMAIN/FUZZ" \
    -w "$WORDLIST" \
    -mc 200,403,301 \
    -t 50 -s \
    -of json \
    -o "${PASSIVE_DIR}/ffuf_legacy.json"

    jq -r '.results[].url' "${PASSIVE_DIR}/ffuf_legacy.json" 2>/dev/null \
    | sort -u \
    > "${PASSIVE_DIR}/legacy_paths.txt"
    
    echo "    -> $(wc -l < "${PASSIVE_DIR}/legacy_paths.txt") rutes legacy trobades"
else
    echo -e "${YELLOW}[!] Wordlist no trobada: $WORDLIST (saltant pas)${NC}"
    touch "${PASSIVE_DIR}/legacy_paths.txt"
fi
check_error

# -----------------------------
# 4️⃣ Unificació i Filtratge
# -----------------------------
show_progress 4 "Unificant i filtrant resultats..."

cat "${PASSIVE_DIR}/wayback_raw.txt" \
    "${PASSIVE_DIR}/js_endpoints.txt" \
    "${PASSIVE_DIR}/legacy_paths.txt" \
| sort -u \
> "${PASSIVE_DIR}/all_endpoints.txt"

# Filtrar fitxers interessants (Backups, Configs, etc.)
grep -Ei "\
backup|\.bak|\.old|\.zip|\.tar|\.gz|\.7z|\
\.sql|\.db|\.sqlite|\
\.env|config|settings|\
admin|login|auth|token|secret|key|\
test|dev|staging|debug|\
\.json|\.xml" \
"${PASSIVE_DIR}/all_endpoints.txt" \
| sort -u \
> "${PASSIVE_DIR}/interesting_candidates.txt"
check_error

echo "    -> $(wc -l < "${PASSIVE_DIR}/interesting_candidates.txt") candidats interessants"

# -----------------------------
# 5️⃣ Validació (Liveness)
# -----------------------------
show_progress 5 "Comprovant URLs vives (HTTPX)..."

httpx -l "${PASSIVE_DIR}/interesting_candidates.txt" \
-silent -status-code -follow-redirects \
-no-color \
> "${PASSIVE_DIR}/alive_interesting.txt"
check_error

echo "    -> $(wc -l < "${PASSIVE_DIR}/alive_interesting.txt") URLs vives i interessants"

# -----------------------------
# 6️⃣ Tecnologies i Mètodes
# -----------------------------
show_progress 6 "Detectant tecnologies i mètodes..."

httpx -l "${PASSIVE_DIR}/alive_interesting.txt" \
-tech-detect -x GET,POST,PUT,DELETE,PATCH,OPTIONS -silent \
> "${PASSIVE_DIR}/tech_and_methods.txt"
check_error

# -----------------------------
# 7️⃣ GF Patterns
# -----------------------------
show_progress 7 "Aplicant patrons GF..."

GF_TEMPLATES=(xss sqli lfi ssrf ssti rce idor redirect)

for tpl in "${GF_TEMPLATES[@]}"; do
    gf "$tpl" "${PASSIVE_DIR}/all_endpoints.txt" \
    | sort -u \
    > "${GF_DIR}/${tpl}.txt" || true
done

# Custom GF interesting params
grep -Ei "[\?&](id|file|path|url|redirect|next)=" "${PASSIVE_DIR}/all_endpoints.txt" \
> "${GF_DIR}/params_interesting.txt" || [ $? -eq 1 ]
check_error

echo
echo -e "${GREEN}================== RESUM ==================${NC}"
echo "Total Endpoints: $(wc -l < "${PASSIVE_DIR}/all_endpoints.txt")"
echo "Vives (Interessants): $(wc -l < "${PASSIVE_DIR}/alive_interesting.txt")"
echo "GF XSS: $(wc -l < "${GF_DIR}/xss.txt")"
echo "GF SQLi: $(wc -l < "${GF_DIR}/sqli.txt")"
echo
echo -e "${GREEN}[✓] Recon Passiu/Legacy completat!${NC}"
