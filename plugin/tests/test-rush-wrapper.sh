#!/usr/bin/env bash
# Behavior test for the download step of plugin/bin/rush-wrapper.sh (#13).
# Pure bash, no framework dependency.
#
# What must hold: a file only becomes ~/bin/Rush when it matches the release's
# Rush.sha256, and ~/bin/.Rush.version is only written after that. So a failed
# first download is tried again on the next start, and a failed upgrade keeps
# the program that was there.
#
# Hermetic: HOME is a temp dir, the wrapper runs from a temp plugin root with
# its own plugin.json (pin 9.9.9), and `curl` is a stand-in first on PATH that
# serves files from $SERVER. No network, nothing outside the temp dir.
#
# Run: bash plugin/tests/test-rush-wrapper.sh
#      WRAPPER_BASH=/bin/bash picks the shell that runs the wrapper.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WRAPPER_BASH="${WRAPPER_BASH:-/bin/bash}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
failures=0

check() {
    local label="$1" expected="$2" got="$3"
    if [[ "$got" == "$expected" ]]; then
        echo "ok   - $label"
    else
        echo "FAIL - $label"
        echo "       expected: $expected"
        echo "       got: $got"
        failures=$((failures + 1))
    fi
}

mkdir -p "$TMP/plugin/bin" "$TMP/plugin/.claude-plugin" "$TMP/stub"
cp "$SCRIPT_DIR/../bin/rush-wrapper.sh" "$TMP/plugin/bin/"
echo '{ "version": "9.9.10", "binaryVersion": "9.9.9" }' > "$TMP/plugin/.claude-plugin/plugin.json"

# The stand-in curl. Like the real one, an HTTP error is exit 22 with no file
# when -f is given, and exit 0 with the error page as the file when it is not.
# $SERVER/<asset>.status overrides an asset's HTTP status (default 200; 404 when
# the asset does not exist). With $SERVER/together, two downloads overlap: the
# second one opens its file while the first is halfway, and gets its content only
# after the first wrapper has installed (or after 3 s, if it never does).
cat > "$TMP/stub/curl" <<'STUB'
#!/usr/bin/env bash
url="" out="" fail=false
while [[ $# -gt 0 ]]; do
    case "$1" in
        -o) out="$2"; shift ;;
        --max-time) shift ;;
        http*) url="$1" ;;
        --fail) fail=true ;;
        --*) ;;
        -*f*) fail=true ;;
    esac
    shift
done
[[ -n "$out" ]] || out=/dev/stdout
base="https://github.com/PsychQuant/rush/releases/download/v9.9.9"
case "$url" in
    https://api.github.com/repos/PsychQuant/rush/releases/tags/v9.9.9)
        printf '"browser_download_url": "%s"\n' "$base/Rush" "$base/Rush.sha256" > "$out"
        exit 0 ;;
    "$base"/*) asset="$SERVER/${url##*/}" ;;
    *) echo "unexpected URL: $url" >&2; exit 6 ;;
esac
status=200
[[ -f "$asset" ]] || status=404
[[ -f "$asset.status" ]] && status=$(cat "$asset.status")
if [[ "$status" -ge 400 ]]; then
    $fail && exit 22
    echo "<html>$status</html>" > "$out"
    exit 0
fi
if [[ "$asset" == */Rush && -f "$SERVER/together" ]]; then
    wait_for() { for _ in $(seq 30); do [[ -e "$1" ]] && return; sleep 0.1; done; }
    if mkdir "$SERVER/first" 2>/dev/null; then
        exec 3> "$out"
        half=$(($(wc -c < "$asset") / 2))
        head -c "$half" "$asset" >&3
        : > "$SERVER/halfway"
        wait_for "$SERVER/second"
        tail -c +"$((half + 1))" "$asset" >&3
    else
        wait_for "$SERVER/halfway"
        exec 3> "$out"
        : > "$SERVER/second"
        wait_for "$HOME/bin/.Rush.version"
        cat "$asset" >&3
    fi
    exit 0
fi
cat "$asset" > "$out"
STUB
chmod +x "$TMP/stub/curl"

# A fresh machine and a good release of Rush 9.9.9.
new_case() {
    CASE_HOME="$(mktemp -d "$TMP/home.XXXXXX")"
    SERVER="$(mktemp -d "$TMP/server.XXXXXX")"
    export SERVER
    printf '#!/bin/sh\necho "Rush 9.9.9 ran: $*"\n' > "$SERVER/Rush"
    shasum -a 256 "$SERVER/Rush" | awk '{ print $1 }' > "$SERVER/Rush.sha256"
}
install_old() {
    mkdir -p "$CASE_HOME/bin"
    printf '#!/bin/sh\necho "Rush 1.0.0 ran: $*"\n' > "$CASE_HOME/bin/Rush"
    chmod +x "$CASE_HOME/bin/Rush"
    echo "1.0.0" > "$CASE_HOME/bin/.Rush.version"
}
run_wrapper() {
    out="$(HOME="$CASE_HOME" PATH="$TMP/stub:$PATH" \
        "$WRAPPER_BASH" "$TMP/plugin/bin/rush-wrapper.sh" --version 2> "$TMP/stderr")"
    code=$?
}
files() { find "$CASE_HOME/bin" -mindepth 1 -exec basename {} \; | LC_ALL=C sort | tr '\n' ' '; }
sidecar() { cat "$CASE_HOME/bin/.Rush.version" 2>/dev/null; }

# A failed first download leaves nothing behind, and the next start installs.
expect_not_installed_then_recovers() {
    local label="$1" reason="$2"
    run_wrapper
    check "$label → says why" "ERROR — $reason" "$(grep -o "ERROR — $reason" "$TMP/stderr")"
    check "$label → exit 1" "1" "$code"
    check "$label → nothing runs" "" "$out"
    check "$label → no program, no version file, no leftovers" "" "$(files)"
    rm -f "$SERVER"/*.status
    printf '#!/bin/sh\necho "Rush 9.9.9 ran: $*"\n' > "$SERVER/Rush"
    shasum -a 256 "$SERVER/Rush" | awk '{ print $1 }' > "$SERVER/Rush.sha256"
    run_wrapper
    check "$label → next start downloads again" "Rush 9.9.9 ran: --version" "$out"
}

# Case 1: good release, with a half download that a killed run left long ago.
new_case
mkdir -p "$CASE_HOME/bin"
touch -t 202001010000 "$CASE_HOME/bin/Rush.tmp" "$CASE_HOME/bin/Rush.tmp.123"
run_wrapper
check "good release → program runs" "Rush 9.9.9 ran: --version" "$out"
check "good release → version file" "9.9.9" "$(sidecar)"
check "good release → no leftovers" ".Rush.version Rush " "$(files)"

# Case 2: the download answers with an HTTP error page.
new_case
echo 503 > "$SERVER/Rush.status"
expect_not_installed_then_recovers "HTTP 503" "download failed"

# Case 3: status 200, but the content is not the released program.
new_case
echo "<html>sign in</html>" > "$SERVER/Rush"
expect_not_installed_then_recovers "wrong content" "the downloaded file does not match"

# Case 4: the release has no Rush.sha256, so nothing can be compared.
new_case
rm "$SERVER/Rush.sha256"
expect_not_installed_then_recovers "no Rush.sha256" "could not get the checksum"

# Case 5: neither checksum is available. Two missing values are not a match.
new_case
rm "$SERVER/Rush.sha256"
printf '#!/bin/sh\nexit 127\n' > "$TMP/stub/shasum"
chmod +x "$TMP/stub/shasum"
run_wrapper
rm "$TMP/stub/shasum"
check "no checksum on either side → not installed" "" "$(files)"

# Case 6: a failed upgrade keeps the old program and its version file.
new_case
install_old
echo "<html>sign in</html>" > "$SERVER/Rush"
run_wrapper
check "failed upgrade → old program runs" "Rush 1.0.0 ran: --version" "$out"
check "failed upgrade → version file unchanged" "1.0.0" "$(sidecar)"
check "failed upgrade → no leftovers" ".Rush.version Rush " "$(files)"

# Case 7: the verified file cannot be moved into place.
new_case
install_old
printf '#!/bin/sh\nexit 1\n' > "$TMP/stub/mv"
chmod +x "$TMP/stub/mv"
run_wrapper
rm "$TMP/stub/mv"
check "mv fails → old program runs" "Rush 1.0.0 ran: --version" "$out"
check "mv fails → version file unchanged" "1.0.0" "$(sidecar)"

# Case 8: two sessions start for the first time at once.
new_case
: > "$SERVER/together"
for i in 1 2; do
    HOME="$CASE_HOME" PATH="$TMP/stub:$PATH" \
        "$WRAPPER_BASH" "$TMP/plugin/bin/rush-wrapper.sh" "session-$i" > "$TMP/session-$i" 2>/dev/null &
done
wait
check "two first starts → session 1 runs" "Rush 9.9.9 ran: session-1" "$(cat "$TMP/session-1")"
check "two first starts → session 2 runs" "Rush 9.9.9 ran: session-2" "$(cat "$TMP/session-2")"
check "two first starts → no leftovers" ".Rush.version Rush " "$(files)"

if [[ $failures -eq 0 ]]; then
    echo "All rush-wrapper tests passed."
    exit 0
else
    echo "$failures test(s) failed."
    exit 1
fi
