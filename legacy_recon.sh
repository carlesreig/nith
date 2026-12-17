#!/bin/bash

set -o pipefail

export PATH=$PATH:$HOME/go/bin

# Imports
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common_utils.sh"

# Número de versió
VERSION="v1.3"

# flag per netejar fitxers temporals, per defecte true
CLEAN_TEMP_FILES=true
TOTAL_STEPS=7
EXIT_ON_ERROR=false

# --- INICI TEMPS ---
START_TIME=$(date +%s)

if [[ ${NITH_WORKER:-} != 1 ]]; then
    echo -e "${ORANGE}
░█▀█░▀█▀░▀█▀░█░█░░░█░░░█▀▀░█▀▀░█▀█░█▀▀░█░█
░█░█░░█░░░█░░█▀█░░░█░░░█▀▀░█░█░█▀█░█░░░░█░
░▀░▀░▀▀▀░░▀░░▀░▀░░░▀▀▀░▀▀▀░▀▀▀░▀░▀░▀▀▀░░▀░
${NC}"
    echo -e "${YELLOW}Versió: ${VERSION}${NC}"
fi

# --- 0. Domini ---
if [[ ${NITH_WORKER:-} == 1 ]]; then
    DOMAIN=$NITH_DOMAIN
else
    read -r -p "Introdueix el domini (format DOMINI.TLD): " DOMAIN
fi
[[ -z "$DOMAIN" ]] && echo -e "${RED}[!] Domini buit${NC}" && exit 1

SAFE_DOMAIN=$(echo "$DOMAIN" | tr '.' '_')
BASE_DIR="recon_${SAFE_DOMAIN}"
STATE_FILE="$BASE_DIR/.recon_state_legacy"
if [[ ${NITH_WORKER:-} != 1 ]]; then
    run_recon_supervisor "$SCRIPT_DIR/legacy_recon.sh" "$DOMAIN" "$BASE_DIR"
    exit $?
fi
mkdir -p "$BASE_DIR"

echo -e "${GREEN}[*] Recon Passiu i Legacy per: $DOMAIN${NC}"
echo -e "${GREEN}[*] Resultats a: $BASE_DIR${NC}"

# Inicialitzar estat
init_or_load_state STEP1_COLLECT STEP2_NORMALIZE STEP3_JS STEP4_LEGACY STEP5_UNIFY STEP6_ALIVE STEP7_GF

# -----------------------------
# 1️⃣ Recol·lecció + filtratge inicial
# -----------------------------
if [[ "$STEP1_COLLECT" != "done" ]] && (( ${NITH_RESUME_AFTER:-0} < 1 )); then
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
RET=$?

echo "    -> $(wc -l < "${BASE_DIR}/wayback_raw.txt") URLs després de filtratge inicial"
(exit $RET)
check_error
if [ $RET -eq 0 ]; then mark_done STEP1_COLLECT; fi
fi

# -----------------------------
# 2️⃣ Deduplicació + normalització + priorització
# -----------------------------
if [[ "$STEP2_NORMALIZE" != "done" ]] && (( ${NITH_RESUME_AFTER:-0} < 2 )); then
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
RET=$?

echo "    -> $(wc -l < "${BASE_DIR}/priority_urls.txt") URLs prioritàries"
(exit $RET)
check_error
if [ $RET -eq 0 ]; then mark_done STEP2_NORMALIZE; fi
fi

# -----------------------------
# 3️⃣ JS Recon (Katana)
# -----------------------------
if [[ "$STEP3_JS" != "done" ]] && (( ${NITH_RESUME_AFTER:-0} < 3 )); then
show_progress 3 "Analitzant JS (Katana)..."

JS_RAW="${BASE_DIR}/js_endpoints_raw.txt"
stdbuf -oL katana -list "${BASE_DIR}/priority_urls.txt" -jc -d 2 -silent -nc \
>> "$JS_RAW"
RET=$?
(exit "$RET")
check_error
if [ "$RET" -ne 0 ]; then exit "$RET"; fi
sort -u "$JS_RAW" > "${BASE_DIR}/js_endpoints.txt"
rm -f "$JS_RAW"

RET=$?

echo "    -> $(wc -l < "${BASE_DIR}/js_endpoints.txt") endpoints JS"
(exit $RET)
check_error
if [ $RET -eq 0 ]; then mark_done STEP3_JS; fi
fi

# -----------------------------
# 4️⃣ Legacy Paths (FFUF optimitzat)
# -----------------------------
if [[ "$STEP4_LEGACY" != "done" ]] && (( ${NITH_RESUME_AFTER:-0} < 4 )); then
show_progress 4 "Bruteforce legacy (FFUF optimitzat)..."

WORDLIST="/usr/share/seclists/Discovery/Web-Content/raft-medium-directories.txt"

if [[ -f "$WORDLIST" ]]; then
    timeout --foreground 20m ffuf -u "https://$DOMAIN/FUZZ" \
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
RET=$?
(exit $RET)
check_error
if [ $RET -eq 0 ]; then mark_done STEP4_LEGACY; fi
fi


# -----------------------------
# 5️⃣ Unificació final
# -----------------------------
if [[ "$STEP5_UNIFY" != "done" ]] && (( ${NITH_RESUME_AFTER:-0} < 5 )); then
show_progress 5 "Unificant resultats finals..."

cat \
"${BASE_DIR}/priority_urls.txt" \
"${BASE_DIR}/js_endpoints.txt" \
"${BASE_DIR}/legacy_paths.txt" \
| sort -u \
> "${BASE_DIR}/all_endpoints.txt"
RET=$?

echo "    -> $(wc -l < "${BASE_DIR}/all_endpoints.txt") endpoints totals"
(exit $RET)
check_error
if [ $RET -eq 0 ]; then mark_done STEP5_UNIFY; fi
fi

# -----------------------------
# 6️⃣ Liveness + tecnologies
# -----------------------------
if [[ "$STEP6_ALIVE" != "done" ]] && (( ${NITH_RESUME_AFTER:-0} < 6 )); then
show_progress 6 "Validant URLs vives..."

httpx -l "${BASE_DIR}/all_endpoints.txt" \
-silent -follow-redirects -json \
| jq -r 'if .final_url then .final_url else .url end' \
| sort -u \
> "${BASE_DIR}/alive_interesting.txt"
RET1=$?
(exit $RET1)
check_error

httpx -l "${BASE_DIR}/alive_interesting.txt" \
-tech-detect -x GET,POST,PUT,DELETE,PATCH,OPTIONS -silent \
> "${BASE_DIR}/tech_and_methods.txt"
RET2=$?
if [ $RET1 -eq 0 ] && [ $RET2 -eq 0 ]; then mark_done STEP6_ALIVE; fi
fi

# -----------------------------
# 7️⃣ GF patterns (sobre URLs vives)
# -----------------------------
if [[ "$STEP7_GF" != "done" ]] && (( ${NITH_RESUME_AFTER:-0} < 7 )); then
show_progress 7 "Aplicant patrons GF sobre endpoints vius..."

GF_TEMPLATES=(xss sqli lfi ssrf ssti rce idor redirect)

for tpl in "${GF_TEMPLATES[@]}"; do
    gf "$tpl" "${BASE_DIR}/alive_interesting.txt" \
    | sort -u \
    > "${BASE_DIR}/${tpl}.txt" || true
    remove_if_empty "${BASE_DIR}/${tpl}.txt"
done
mark_done STEP7_GF
fi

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

if (( ${NITH_RESUME_AFTER:-0} == 0 )); then
    for f in "${TEMP_FILES[@]}"; do
        if [[ -f "${BASE_DIR}/$f" ]]; then
            rm -f "${BASE_DIR}/$f" 2>/dev/null
        fi
    done
    echo -e "${GREEN}[OK] Neteja completada${NC}"
else
    echo -e "${YELLOW}[*] Es conserven els fitxers temporals per reprendre el pas pendent.${NC}"
fi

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
print_elapsed_time "$START_TIME"
