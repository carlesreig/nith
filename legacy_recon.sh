#!/bin/bash

# --- Demanar domini ---
read -p "Introdueix el domini (format DOMINI.TLD): " DOMAIN

if [[ -z "$DOMAIN" ]]; then
  echo "[!] Domini no vàlid"
  exit 1
fi

BASE_DIR="recon_${DOMAIN}/passive"
GF_DIR="${BASE_DIR}/gf"

mkdir -p "$GF_DIR"

echo "[*] Recon passiu per a: $DOMAIN"
echo "[*] Resultats a: $BASE_DIR"
echo

# -------------------------------
# 1️⃣ Wayback Machine
# -------------------------------
echo "[+] Obtenint URLs històriques (Wayback)..."
waybackurls "$DOMAIN" | sort -u > "$BASE_DIR/wayback_all.txt"

echo "    -> $(wc -l < "$BASE_DIR/wayback_all.txt") URLs trobades"

# --------------------------------------------
# 2️⃣ Filtrar endpoints interessants
# --------------------------------------------
echo "[+] Filtrant endpoints sensibles..."

grep -Ei "\
backup|\.bak|\.old|\.zip|\.tar|\.gz|\.7z|\
\.sql|\.db|\.sqlite|\
\.env|config|settings|\
admin|login|auth|token|secret|key|\
test|dev|staging|debug|\
\.json|\.xml" \
"$BASE_DIR/wayback_all.txt" | sort -u > "$BASE_DIR/wayback_interesting.txt"

echo "    -> $(wc -l < "$BASE_DIR/wayback_interesting.txt") endpoints interessants"

# --------------------------------------------
# 3️⃣ Comprovar quines URLs encara estan vives
# --------------------------------------------
echo "[+] Comprovant URLs vives..."

cat "$BASE_DIR/wayback_interesting.txt" | \
httpx -silent -follow-redirects > "$BASE_DIR/alive_urls.txt"

echo "    -> $(wc -l < "$BASE_DIR/alive_urls.txt") URLs vives"

# --------------------------------------------
# 4️⃣ GF templates
# --------------------------------------------
echo "[+] Aplicant GF templates..."

cat "$BASE_DIR/alive_urls.txt" | gf xss   > "$GF_DIR/xss.txt"
cat "$BASE_DIR/alive_urls.txt" | gf sqli  > "$GF_DIR/sqli.txt"
cat "$BASE_DIR/alive_urls.txt" | gf lfi   > "$GF_DIR/lfi.txt"
cat "$BASE_DIR/alive_urls.txt" | gf ssrf  > "$GF_DIR/ssrf.txt"

# GF custom "interesting"
cat "$BASE_DIR/alive_urls.txt" | \
grep -Ei "id=|file=|path=|url=|redirect=|next=" \
> "$GF_DIR/interesting.txt"

echo "[✓] Recon passiu complet!"
