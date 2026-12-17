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
    if [[ -n ${NITH_STEP_FILE:-} ]]; then
        printf '%s\n' "$step" > "${NITH_STEP_FILE}.tmp" &&
            mv -f -- "${NITH_STEP_FILE}.tmp" "$NITH_STEP_FILE" || {
                echo "[!] No s'ha pogut registrar el pas actual." >&2
                exit 1
            }
    fi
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

upload_recon_results() (
    local base_dir=$1 remote=$2 staging file target list

    if [[ -z "$remote" || "$remote" != *:* ]]; then
        echo "[!] Configura NITH_RCLONE_REMOTE amb un destí rclone, per exemple drive:NitH." >&2
        return 1
    fi
    if ! command -v rclone >/dev/null 2>&1 || ! command -v gzip >/dev/null 2>&1; then
        echo "[!] Cal instal·lar rclone i gzip per enviar els resultats." >&2
        return 1
    fi
    staging=$(mktemp -d) || { echo "[!] No s'ha pogut crear la còpia temporal." >&2; return 1; }
    trap 'rm -rf -- "$staging"' EXIT
    mkdir -- "$staging/results" || return 1
    if ! cp -a -- "$base_dir/." "$staging/results/"; then
        echo "[!] No s'han pogut copiar els resultats." >&2
        return 1
    fi
    list="$staging/files"
    if ! find "$staging/results" -type f -size +1048576c -print0 > "$list"; then
        echo "[!] No s'han pogut identificar els fitxers grans." >&2
        return 1
    fi
    while IFS= read -r -d '' file; do
        target="${file}.gz"
        if [[ -e "$target" || -L "$target" ]]; then
            echo "[!] No es pot comprimir: ja existeix $target." >&2
            return 1
        fi
        if ! gzip -c -- "$file" > "$target"; then
            echo "[!] No s'ha pogut comprimir $file." >&2
            return 1
        fi
        rm -- "$file" || return 1
    done < "$list"
    target="${remote%/}/${base_dir##*/}"
    if ! rclone copy "$staging/results" "$target"; then
        echo "[!] Ha fallat l'enviament a $target; els originals es conserven." >&2
        return 1
    fi
    echo "[✓] Resultats enviats a $target."
)

offer_recon_upload() {
    local base_dir=$1 state_file=$2 answer
    if ! find "$base_dir" -type f ! -name '.recon_state*' -print -quit | grep -q .; then
        return 0
    fi
    if [[ -f "$state_file" ]] && grep -qE '^STEP[0-9]+_[^=]+=pending$' "$state_file"; then
        echo "[!] Hi ha passos pendents: els resultats poden ser parcials."
    fi
    if [[ -n ${NITH_RCLONE_REMOTE:-} ]]; then
        echo "[*] Destí remot: ${NITH_RCLONE_REMOTE%/}/${base_dir##*/}"
    else
        echo "[*] No hi ha cap destí configurat a NITH_RCLONE_REMOTE."
    fi
    read -r -p "Vols enviar els resultats a la carpeta remota? [s/N] " answer </dev/tty || return 0
    case "$answer" in
        s|S|si|SI|Si|sí|Sí|SÍ) upload_recon_results "$base_dir" "${NITH_RCLONE_REMOTE:-}" ;;
        *) echo "[*] Resultats no enviats." ;;
    esac
}

# Supervises the complete recon in a separate process group so that every
# pipeline and its children can be paused together.
run_recon_supervisor() {
    local script=$1 domain=$2 base_dir=$3
    local pid status key paused=false interactive=false last_update=$SECONDS
    local file newest newest_time mtime size last start_time now processes chunk
    local output_file= output_fd= step_file= panel_visible=false panel_rows=0
    local resume_after=0 current_step= state_line= already_done=false
    local -a activity_lines=()

    clear_activity() {
        if $panel_visible; then
            printf '\r\033[%sA\033[J' "$panel_rows"
            panel_visible=false
        fi
    }

    draw_activity() {
        local line rows columns
        read -r rows columns < <(stty size </dev/tty 2>/dev/null) || true
        [[ ${columns:-0} -gt 1 ]] || columns=80
        [[ ${rows:-0} -gt 1 ]] || rows=24
        # Disable wrapping so each status entry always occupies exactly one row.
        printf '\033[?7l'
        panel_rows=0
        for line in "${activity_lines[@]}"; do
            while [[ -n "$line" ]] && (( panel_rows < rows - 1 )); do
                printf '%s\033[K\n' "${line:0:columns-1}"
                line=${line:columns-1}
                ((panel_rows += 1))
            done
        done
        printf '\033[?7h'
        panel_visible=true
    }

    flush_worker_output() {
        local had_output=false
        while IFS= read -r -N 4096 -u "$output_fd" chunk || [[ -n "$chunk" ]]; do
            if ! $had_output; then
                clear_activity
                had_output=true
            fi
            printf '%s' "$chunk"
        done
        if $had_output && ((${#activity_lines[@]})); then
            printf '\n'
            draw_activity
        fi
    }

    stop_worker() {
        local attempts=0
        kill -TERM -- "-$pid" 2>/dev/null
        kill -CONT -- "-$pid" 2>/dev/null
        while ps -eo pgid=,stat= | awk -v group="$pid" \
            '$1 == group && $2 !~ /^Z/ { found=1 } END { exit !found }'; do
            if (( attempts >= 30 )); then
                kill -KILL -- "-$pid" 2>/dev/null
                break
            fi
            sleep 0.1
            ((attempts += 1))
        done
        wait "$pid" 2>/dev/null
        attempts=0
        while ps -eo pgid=,stat= | awk -v group="$pid" \
            '$1 == group && $2 !~ /^Z/ { found=1 } END { exit !found }'; do
            if (( attempts >= 30 )); then
                echo "[!] No s'han pogut aturar tots els processos del pas." >&2
                return 1
            fi
            sleep 0.1
            ((attempts += 1))
        done
    }

    cleanup_supervisor() {
        stop_worker
        if $interactive; then
            flush_worker_output
            clear_activity
            exec {output_fd}<&-
            rm -f -- "$output_file"
            rm -f -- "$step_file" "${step_file}.tmp"
        fi
    }

    start_worker() {
        if $interactive; then
            NITH_WORKER=1 NITH_DOMAIN="$domain" NITH_STEP_FILE="$step_file" \
                NITH_RESUME_AFTER="$resume_after" setsid bash "$script" </dev/null >>"$output_file" 2>&1 &
        else
            NITH_WORKER=1 NITH_DOMAIN="$domain" setsid bash "$script" </dev/null &
        fi
        pid=$!
    }

    if ! command -v setsid >/dev/null 2>&1; then
        echo "[!] Cal 'setsid' per supervisar el recon." >&2
        return 1
    fi

    [[ -t 0 && -t 1 ]] && interactive=true
    if $interactive; then
        echo "[Controls] [p]: pausar | [r]: reprendre | [s]: saltar pas | Ctrl+C: aturar"
    fi

    start_time=$(date +%s)
    echo "[Activitat] Iniciant el recon; s'informarà de l'estat cada 10 segons."
    if $interactive; then
        output_file=$(mktemp) || return 1
        step_file=$(mktemp) || { rm -f -- "$output_file"; return 1; }
        exec {output_fd}<"$output_file"
    fi
    start_worker
    trap 'cleanup_supervisor' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP

    while kill -0 "$pid" 2>/dev/null; do
        key=
        if $interactive; then
            read -r -s -n 1 -t 1 key </dev/tty || true
        else
            sleep 1
        fi

        if $interactive; then
            flush_worker_output
        fi
        case "$key" in
            p|P)
                if ! $paused && kill -STOP -- "-$pid" 2>/dev/null; then
                    paused=true
                    $interactive && clear_activity
                    activity_lines=()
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
            s|S)
                if ! $paused; then
                    kill -STOP -- "-$pid" 2>/dev/null || continue
                fi
                current_step=
                IFS= read -r current_step < "$step_file" || true
                if [[ ! "$current_step" =~ ^[1-7]$ ]] || (( current_step <= resume_after )); then
                    echo "[Salt] Encara no hi ha cap pas actiu per saltar."
                    if ! $paused; then kill -CONT -- "-$pid" 2>/dev/null; fi
                    continue
                fi
                already_done=false
                while IFS= read -r state_line; do
                    if [[ "$state_line" == STEP"${current_step}"_*=done ]]; then
                        already_done=true
                        break
                    fi
                done < "$STATE_FILE"
                echo "[Salt] Aturant les tasques del pas $current_step..."
                if ! stop_worker; then
                    exit 1
                fi
                flush_worker_output
                clear_activity
                activity_lines=()
                resume_after=$current_step
                paused=false
                if $already_done; then
                    echo "[Salt] El pas $current_step ja havia acabat."
                else
                    echo "[Salt] Pas $current_step saltat; queda pendent per a una altra execució."
                fi
                start_worker
                last_update=$SECONDS
                ;;
        esac

        if ! $paused && (( SECONDS - last_update >= 10 )); then
            processes=$(ps -eo pgid=,stat=,time=,comm= | awk -v group="$pid" \
                '$1 == group && $2 !~ /^Z/ { printf "%s (%s, CPU %s) ", $4, $2, $3 }') || processes=
            $interactive && clear_activity
            activity_lines=()
            if [[ -n "$processes" ]]; then
                activity_lines+=("[Activitat] Processos: $processes")
            else
                activity_lines+=("[Activitat] No s'han pogut identificar processos actius del recon.")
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
                activity_lines+=("[Activitat] ${newest##*/} | $size bytes | actualitzat ${mtime%%.*} (fa $((now - newest_time)) s)")
                [[ -n "$last" ]] && activity_lines+=("[Última línia] $last")
            else
                activity_lines+=("[Activitat] Cap fitxer de resultats actualitzat durant aquesta execució.")
            fi
            activity_lines+=("[Activitat] Sense canvis al fitxer no implica bloqueig: algunes eines retenen la sortida.")
            if $interactive; then
                draw_activity
            else
                printf '\n%s\n' "${activity_lines[@]}"
            fi
            last_update=$SECONDS
        fi
    done
    wait "$pid"
    status=$?
    if $interactive; then
        flush_worker_output
        clear_activity
        exec {output_fd}<&-
        rm -f -- "$output_file"
        rm -f -- "$step_file" "${step_file}.tmp"
    fi
    trap - EXIT INT TERM HUP
    if (( status == 0 )) && $interactive; then
        offer_recon_upload "$base_dir" "$STATE_FILE" || return 1
    fi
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