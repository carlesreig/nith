#!/usr/bin/env bash

# ================= COLORS =================
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
ORANGE='\033[38;5;208m'
BLUE='\033[0;34m'
NC='\033[0m'

# ================= HELPERS =================

# Mostra el progrés del script
# Requereix la variable global TOTAL_STEPS
show_progress() {
    local step=$1
    local msg=$2
    local total=${TOTAL_STEPS:-7}
    local percent=$((step * 100 / total))
    local timestamp=$(date +"%H:%M %d/%m")
    echo -e "\n${BLUE}[Pas ${step}/${total}]${NC} ${YELLOW}${msg}${NC} (${percent}%) ${timestamp}"
}

# Actualitza la línia actual amb informació
live_update() {
    local text="$1"
    printf "\r${GREEN}↳ %s${NC}\033[K" "$text" >&2
}

# Comprova l'error del comandament anterior ($?)
# Comportament controlat per la variable global EXIT_ON_ERROR (per defecte: true)
check_error() {
    local exit_code=$?
    local should_exit=${EXIT_ON_ERROR:-true}

    if [ $exit_code -ne 0 ]; then
        echo -e "\n${RED}[!] Error crític en el pas anterior.${NC}"
        if [ "$should_exit" = "true" ]; then
            exit 1
        fi
    else
        echo -e "\n${GREEN}[OK] Pas completat.${NC}"
    fi
}

# Elimina fitxer si està buit
remove_if_empty() {
    if [ -f "$1" ] && [ ! -s "$1" ]; then
        rm -f "$1"
    fi
}

# Imprimeix el temps total d'execució
# Requereix el timestamp d'inici com a argument
print_elapsed_time() {
    local start_time=$1
    local end_time=$(date +%s)
    local elapsed=$((end_time - start_time))
    
    printf "\n${ORANGE}Temps total: %02d:%02d:%02d${NC}\n" \
    $((elapsed/3600)) $(((elapsed%3600)/60)) $((elapsed%60))
}

# ================= STATE MANAGEMENT =================

load_state() {
    [ -f "$STATE_FILE" ] && source "$STATE_FILE"
}

mark_done() {
    local step_name=$1
    [ -f "$STATE_FILE" ] && sed -i "s/^${step_name}=.*/${step_name}=done/" "$STATE_FILE"
}

init_or_load_state() {
    if [ -f "$STATE_FILE" ]; then
        echo -e "${YELLOW}[!] Estat previ detectat.${NC}"
        load_state
        echo -e "${GREEN}[*] Reprenent execució...${NC}"
    else
        echo -e "${GREEN}[*] Iniciant nou estat...${NC}"
        > "$STATE_FILE"
        for step in "$@"; do
            echo "${step}=pending" >> "$STATE_FILE"
        done
        load_state
    fi
}