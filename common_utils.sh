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

# Supervises the complete recon in a separate process group so that every
# pipeline and its children can be paused together.
run_recon_supervisor() {
    local script=$1 domain=$2 base_dir=$3
    local pid status key paused=false interactive=false last_update=$SECONDS
    local file newest newest_time mtime size last start_time now processes

    if ! command -v setsid >/dev/null 2>&1; then
        echo "[!] Cal 'setsid' per supervisar el recon." >&2
        return 1
    fi

    [[ -t 0 && -t 1 ]] && interactive=true
    if $interactive; then
        echo "[Controls] [p]: pausar | [r]: reprendre | Ctrl+C: aturar"
    fi

    start_time=$(date +%s)
    echo "[Activitat] Iniciant el recon; s'informarà de l'estat cada 10 segons."
    NITH_WORKER=1 NITH_DOMAIN="$domain" setsid bash "$script" </dev/null &
    pid=$!
    trap 'kill -CONT -- "-$pid" 2>/dev/null; kill -TERM -- "-$pid" 2>/dev/null; wait "$pid" 2>/dev/null' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP

    while kill -0 "$pid" 2>/dev/null; do
        key=
        if $interactive; then
            read -r -s -n 1 -t 1 key </dev/tty || true
        else
            sleep 1
        fi

        case "$key" in
            p|P)
                if ! $paused && kill -STOP -- "-$pid" 2>/dev/null; then
                    paused=true
                    echo "[Pausa] Recon pausat. Prem r per reprendre."
                fi
                ;;
            r|R)
                if $paused && kill -CONT -- "-$pid" 2>/dev/null; then
                    paused=false
                    echo "[Pausa] Recon reprès."
                    last_update=$SECONDS
                fi
                ;;
        esac

        if ! $paused && (( SECONDS - last_update >= 10 )); then
            processes=$(ps -eo pgid=,stat=,time=,comm= | awk -v group="$pid" \
                '$1 == group && $2 !~ /^Z/ { printf "%s (%s, CPU %s) ", $4, $2, $3 }') || processes=
            if [[ -n "$processes" ]]; then
                printf '\n[Activitat] Processos: %s\n' "$processes"
            else
                echo
                echo "[Activitat] No s'han pogut identificar processos actius del recon."
            fi
            newest= newest_time=0
            for file in "$base_dir"/*; do
                [[ -f "$file" ]] || continue
                mtime=$(stat -c '%Y' -- "$file") || continue
                if (( mtime >= start_time )) && { [[ -z "$newest" ]] || (( mtime > newest_time )); }; then
                    newest=$file
                    newest_time=$mtime
                fi
            done
            if [[ -n "$newest" ]]; then
                size=$(stat -c '%s' -- "$newest")
                mtime=$(stat -c '%y' -- "$newest")
                now=$(date +%s)
                (( now < newest_time )) && now=$newest_time
                last=$(tail -n 1 -- "$newest" | LC_ALL=C tr -cd '\11\40-\176' | cut -c 1-200)
                printf '[Activitat] %s | %s bytes | actualitzat %s (fa %s s)\n' "${newest##*/}" "$size" "${mtime%%.*}" "$((now - newest_time))"
                [[ -n "$last" ]] && printf '[Última línia] %s\n' "$last"
            else
                echo "[Activitat] Cap fitxer de resultats actualitzat durant aquesta execució."
            fi
            echo "[Activitat] Sense canvis al fitxer no implica bloqueig: algunes eines retenen la sortida."
            last_update=$SECONDS
        fi
    done
    wait "$pid"
    status=$?
    trap - EXIT INT TERM HUP
    return "$status"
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