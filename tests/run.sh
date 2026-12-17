#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP_DIR="$(mktemp -d)"
MOCK_BIN="$TMP_DIR/bin"
MOCK_LOG="$TMP_DIR/mock.log"

cleanup() {
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

assert_file_contains() {
    local file=$1
    local expected=$2
    if ! grep -Fq -- "$expected" "$file"; then
        if [[ -f "$file" ]]; then
            sed -n '1,20p' "$file" >&2
        fi
        fail "$file does not contain: $expected"
    fi
}

mkdir -p "$MOCK_BIN"
export MOCK_LOG
for tool in assetfinder httprobe anew httpx katana gf gau waybackurls jq curl wget nc ncat netcat ssh telnet ffuf; do
    printf '#!/usr/bin/env bash\nMOCK_TOOL=%q exec bash %q "$@"\n' "$tool" "$TEST_DIR/stubs/mock-tool" > "$MOCK_BIN/$tool"
    chmod +x "$MOCK_BIN/$tool"
done
for tool in bash dirname date mkdir tr sed sort grep xargs head tee stdbuf cat rm mv wc stat awk touch sleep timeout setsid tail cut python3 ps mktemp stty cp find gzip cmp chmod; do
    ln -s "$(command -v "$tool")" "$MOCK_BIN/$tool"
done
export PATH="$MOCK_BIN"

echo "Checking shell syntax..."
for script in "$ROOT_DIR"/*.sh "$TEST_DIR"/*.sh "$TEST_DIR"/stubs/*; do
    bash -n "$script" || fail "shell syntax check failed: $script"
done

echo "Testing active recon with mocked tools..."
ACTIVE_DIR="$TMP_DIR/active"
mkdir -p "$ACTIVE_DIR"
(
    cd "$ACTIVE_DIR"
    printf 'example.invalid\n' | bash "$ROOT_DIR/active_recon.sh" >"$TMP_DIR/active.log" 2>&1
) || {
    cat "$TMP_DIR/active.log" >&2
    fail "active recon smoke test failed"
}
assert_file_contains "$ACTIVE_DIR/recon_example_invalid/hosts_example_invalid.txt" "https://example.invalid"
assert_file_contains "$ACTIVE_DIR/recon_example_invalid/endpoints_example_invalid_params.txt" '?id=X'
assert_file_contains "$ACTIVE_DIR/recon_example_invalid/.recon_state" "STEP6_GF=done"

mock_calls_before_resume=$(wc -l < "$MOCK_LOG")
(
    cd "$ACTIVE_DIR"
    printf 'example.invalid\n' | bash "$ROOT_DIR/active_recon.sh" >"$TMP_DIR/active-resume.log" 2>&1
) || {
    cat "$TMP_DIR/active-resume.log" >&2
    fail "active recon resume test failed"
}
mock_calls_after_resume=$(wc -l < "$MOCK_LOG")
[[ "$mock_calls_before_resume" -eq "$mock_calls_after_resume" ]] || fail "active recon reran mocked tools instead of resuming"

echo "Testing failed dependency leaves the step pending..."
FAIL_DIR="$TMP_DIR/failure"
mkdir -p "$FAIL_DIR"
if (
    cd "$FAIL_DIR"
    MOCK_ASSETFINDER_FAIL=1
    export MOCK_ASSETFINDER_FAIL
    printf 'example.invalid\n' | bash "$ROOT_DIR/active_recon.sh" >"$TMP_DIR/failure.log" 2>&1
); then
    fail "active recon succeeded when assetfinder failed"
fi
assert_file_contains "$FAIL_DIR/recon_example_invalid/.recon_state" "STEP1_SUBDOMAINS=pending"

echo "Testing crawler failures leave the step pending..."
for mode in active legacy; do
    work="$TMP_DIR/$mode-katana-failure"
    mkdir -p "$work"
    if (
        cd "$work"
        export MOCK_KATANA_FAIL=1
        printf 'example.invalid\n' | bash "$ROOT_DIR/${mode}_recon.sh" >"$TMP_DIR/$mode-katana-failure.log" 2>&1
    ); then
        fail "$mode recon succeeded when katana failed"
    fi
    if [[ "$mode" == active ]]; then
        assert_file_contains "$work/recon_example_invalid/.recon_state" "STEP3_CRAWL=pending"
    else
        assert_file_contains "$work/recon_example_invalid/.recon_state_legacy" "STEP3_JS=pending"
    fi
done

echo "Testing legacy recon with mocked tools..."
LEGACY_DIR="$TMP_DIR/legacy"
mkdir -p "$LEGACY_DIR"
(
    cd "$LEGACY_DIR"
    printf 'example.invalid\n' | bash "$ROOT_DIR/legacy_recon.sh" >"$TMP_DIR/legacy.log" 2>&1
) || {
    cat "$TMP_DIR/legacy.log" >&2
    fail "legacy recon smoke test failed"
}
assert_file_contains "$LEGACY_DIR/recon_example_invalid/all_endpoints.txt" "https://example.invalid/?id=123"
assert_file_contains "$LEGACY_DIR/recon_example_invalid/.recon_state_legacy" "STEP7_GF=done"

echo "Testing result export..."
printf '#!/usr/bin/env bash\nexec bash %q "$@"\n' "$TEST_DIR/stubs/rclone" > "$MOCK_BIN/rclone"
chmod +x "$MOCK_BIN/rclone"
EXPORT_DIR="$TMP_DIR/export/recon_example_invalid"
mkdir -p "$EXPORT_DIR/nested"
python3 - "$EXPORT_DIR" <<'PY'
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
(root / "threshold.txt").write_bytes(b"a" * 1048576)
(root / "nested" / "large file.txt").write_bytes(b"b" * 1048577)
PY
export MOCK_RCLONE_OUTPUT="$TMP_DIR/uploaded"
source "$ROOT_DIR/common_utils.sh"
upload_recon_results "$EXPORT_DIR" "drive:NitH" > "$TMP_DIR/export.log" 2>&1 || fail "export failed"
[[ -f "$MOCK_RCLONE_OUTPUT/threshold.txt" ]] || fail "threshold file was compressed"
[[ ! -e "$MOCK_RCLONE_OUTPUT/nested/large file.txt" ]] || fail "large file was not compressed"
gzip -cd "$MOCK_RCLONE_OUTPUT/nested/large file.txt.gz" > "$TMP_DIR/decompressed"
cmp "$TMP_DIR/decompressed" "$EXPORT_DIR/nested/large file.txt" || fail "compressed contents changed"
[[ -f "$EXPORT_DIR/nested/large file.txt" ]] || fail "original was removed"
assert_file_contains "$TMP_DIR/export.log" "drive:NitH/recon_example_invalid"

touch "$EXPORT_DIR/nested/large file.txt.gz"
if upload_recon_results "$EXPORT_DIR" "drive:NitH" > "$TMP_DIR/collision.log" 2>&1; then
    fail "export overwrote an existing compressed filename"
fi
assert_file_contains "$TMP_DIR/collision.log" "ja existeix"
rm "$EXPORT_DIR/nested/large file.txt.gz"
if MOCK_RCLONE_FAIL=1 upload_recon_results "$EXPORT_DIR" "drive:NitH" > "$TMP_DIR/upload-failure.log" 2>&1; then
    fail "export succeeded despite rclone failure"
fi
assert_file_contains "$TMP_DIR/upload-failure.log" "Ha fallat"
[[ -f "$EXPORT_DIR/nested/large file.txt" ]] || fail "original was removed after failed upload"
if upload_recon_results "$EXPORT_DIR" "" > "$TMP_DIR/no-remote.log" 2>&1; then
    fail "export accepted a missing remote"
fi
assert_file_contains "$TMP_DIR/no-remote.log" "NITH_RCLONE_REMOTE"

echo "Testing interactive pause, resume, activity, and interruption..."
python3 "$TEST_DIR/test_supervisor.py" "$ROOT_DIR" "$TMP_DIR"

if grep -Eq '^(curl|wget|nc|ncat|netcat|ssh|telnet|ffuf)( |$)' "$MOCK_LOG"; then
    fail "a network-capable command was invoked during the tests"
fi

echo "All tests passed."
