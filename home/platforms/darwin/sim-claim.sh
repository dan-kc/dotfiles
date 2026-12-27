usage() {
    cat <<'USAGE'
Usage: sim-claim [--timeout SECONDS] --test XCODEBUILD_COMMAND [args...]
       sim-claim [--timeout SECONDS] --open BOUND_AGENT_DEVICE BUNDLE_ID [open args...]
       sim-claim [--timeout SECONDS] -- COMMAND [args...]
Wait first-come-first-served for this Mac's one simulator, then:
  --test  run tests that are already built on it, without clones, and release it.
  --open  open the app through an agent's bound command and keep the simulator.
  --      run any other command, which sees SIM_CLAIM_UDID, and release it.
Exit 75: still queued when the timeout ran out. Re-run --open to keep its place.
USAGE
}

mode=""
timeout_s=""
bound=""
while [[ -z "$mode" && $# -gt 0 ]]; do
    case "$1" in
        --timeout) timeout_s="$2"; shift 2 ;;
        --test) mode="test"; shift ;;
        --open) mode=open; bound="$2"; shift 2 ;;
        --) mode=run; shift ;;
        --help|-h) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done
if [[ -z "$mode" || $# -eq 0 ]]; then usage >&2; exit 2; fi
# Agents' shell calls time out at 10 minutes, so they re-run within that budget.
if [[ -z "$timeout_s" ]]; then
    if [[ "$mode" == open ]]; then timeout_s=540; else timeout_s=3600; fi
fi

# Nix shells point this at an SDK without simctl.
DEVELOPER_DIR="$(/usr/bin/env -u DEVELOPER_DIR /usr/bin/xcode-select -p)"
export DEVELOPER_DIR

# Join T3's daemon so agents and scripts share one claim table; waits across daemons fail instantly.
t3_state="$HOME/.t3/userdata/device/agent-device"
state_root="${XDG_STATE_HOME:-$HOME/.local/state}/sim-claim"
state_dir="$state_root/daemon"
version=""
if [[ -f "$t3_state/daemon.json" ]]; then
    t3_pid="$(sed -n 's/.*"pid": *\([0-9]*\).*/\1/p' "$t3_state/daemon.json" | head -1)"
    if [[ -n "$t3_pid" ]] && kill -0 "$t3_pid" 2>/dev/null; then
        state_dir="$t3_state"
        version="$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$t3_state/daemon.json" | head -1)"
    fi
fi
if [[ -z "$version" && -d "$HOME/.t3/tools/agent-device" ]]; then
    version="$(find "$HOME/.t3/tools/agent-device" -mindepth 1 -maxdepth 1 -type d -exec basename {} \; 2>/dev/null | sort -V | tail -1)"
fi
cli="$HOME/.t3/tools/agent-device/$version/node_modules/agent-device/bin/agent-device.mjs"
if [[ -z "$version" || ! -f "$cli" ]]; then
    if [[ "$mode" != open ]] && ! command -v agent-device >/dev/null; then
        echo "sim-claim: install agent-device on PATH or open T3 to install it." >&2
        exit 1
    fi
    cli=""
    state_dir="$t3_state"
fi
queue="$state_root/queue/$udid"
mkdir -p "$state_dir" "$queue"

# A daemon started here outlives this run and serves everyone, so it must not inherit the lock or a
# Nix shell's SDK and xcrun, which has no simctl.
ad() {
    local command=(agent-device)
    if [[ -n "$cli" ]]; then command=(node "$cli"); fi
    /usr/bin/env -u SDKROOT PATH="/usr/bin:$PATH" AGENT_DEVICE_STATE_DIR="$state_dir" \
        AGENT_DEVICE_NO_UPDATE_NOTIFIER=1 "${command[@]}" "$@" </dev/null 9>&-
}

# Queue: one ticket file per waiter, ordered by the enqueue time it holds. Waiters touch their ticket
# on every look, so a stale one has no waiter. Agents re-run within the grace period to keep their place.
grace_s=180
if [[ "$mode" == open ]]; then
    session="$(basename "$(dirname "$bound")")"
else
    project="$(basename "$PWD")"
    session="sim-claim-${project//[^A-Za-z0-9._-]/-}-$$"
fi
ticket="$queue/$session"
enqueue() {
    date +%s%N > "$ticket.tmp"
    mv "$ticket.tmp" "$ticket"
}

queue_order() {
    local now file name
    now="$(date +%s)"
    for file in "$queue"/*; do
        [[ -f "$file" && "$file" != *.tmp ]] || continue
        name="$(basename "$file")"
        if (( now - $(stat -c %Y "$file") > grace_s )) ||
            { [[ "$name" == sim-claim-* ]] && ! kill -0 "${name##*-}" 2>/dev/null; }; then
            rm -f "$file"
            continue
        fi
        echo "$(head -1 "$file") $name"
    done | sort | cut -d' ' -f2
}

booted_by_tests="$state_root/$udid.booted-by-tests"
is_booted() { [[ "$("$xcrun" simctl list devices booted)" == *"$udid"* ]]; }

# The kernel lock covers test runs: the command inherits it, so it frees only when the whole run is
# gone, however it was killed. The agent-device claim covers agents, who hold no process open.
exec 9>>"$state_root/$udid.lock"
has_lock=false
holder=""
has_files() {
    local files=("$1"/*)
    [[ -e "${files[0]}" ]]
}

# An interrupted close ends the session but keeps its claim, which only the same session can take back.
drop_claim() {
    local owner="$1" reopened
    shift
    for _ in 1 2 3; do
        if ad close --session "$owner" --json "$@" >/dev/null 2>&1; then return; fi
        reopened="$(ad open --platform ios --udid "$udid" --session "$owner" --wait 1000 --json 2>&1 || true)"
        if [[ "$reopened" == *DEVICE_IN_USE* && "$(claim_owner)" != "$owner" ]]; then return; fi
    done
    echo "sim-claim: could not release the claim of $owner" >&2
    return 1
}

claim_owner() {
    ad device status --platform ios --udid "$udid" --json 2>/dev/null |
        jq -r '.data.claims[]?.owner.session // empty' 2>/dev/null || true
}

# Any run still claiming the simulator is dead, or it would hold the lock.
release_dead_run() {
    local owner
    owner="$(claim_owner)"
    if [[ "$owner" == sim-claim-* ]]; then
        echo "sim-claim: releasing the claim $owner left when it was killed" >&2
        drop_claim "$owner" || true
    fi
}

claim() {
    local wait_s=$(( deadline - $(date +%s) )) was_booted=true
    (( wait_s > 30 )) && wait_s=30
    (( wait_s < 1 )) && wait_s=1
    if [[ "$has_lock" == false ]]; then
        holder="a test run"
        /usr/bin/lockf -s -t "$wait_s" 9 || return 1
        has_lock=true
        release_dead_run
    fi
    is_booted || was_booted=false
    if [[ "$mode" == open ]]; then
        out="$("$bound" open "$@" --wait "${wait_s}000" --json 2>&1 9>&-)" && rm -f "$booted_by_tests" && return
    else
        out="$(ad open --platform ios --udid "$udid" --session "$session" --wait "${wait_s}000" --json 2>&1)" && {
            if [[ "$was_booted" == false ]]; then touch "$booted_by_tests"; fi
            return
        }
    fi
    if [[ "$out" != *DEVICE_IN_USE* ]]; then
        echo "$out" >&2
        rm -f "$ticket"
        exit 1
    fi
    holder="$(jq -r '.error.details | .owner.session // .session // empty' <<<"$out" 2>/dev/null || true)"
    return 1
}

[[ -f "$ticket" ]] || enqueue
if [[ "$mode" != open ]]; then trap 'rm -f "$ticket"' EXIT; fi
trap 'exit 130' INT
trap 'exit 143' TERM

deadline=$(( $(date +%s) + timeout_s ))
announced=""
while true; do
    touch -c "$ticket"
    order="$(queue_order)"
    position="$(grep -n -x -F "$session" <<<"$order" | cut -d: -f1 || true)"
    if [[ -z "$position" ]]; then
        # Dropped as stale (e.g. the Mac slept); rejoin at the back.
        enqueue
        continue
    fi
    if [[ "$position" == 1 ]]; then
        if claim "$@"; then break; fi
        status="next in line, behind ${holder:-another session}"
    else
        status="queued at position $position, behind $(head -1 <<<"$order")"
        sleep 3
    fi
    if [[ "$status" != "$announced" ]]; then
        echo "sim-claim: $status" >&2
        announced="$status"
    fi
    if (( $(date +%s) >= deadline )); then
        echo "sim-claim: still queued after ${timeout_s}s" >&2
        if [[ "$mode" == open ]]; then
            echo "sim-claim: re-run the same command within ${grace_s}s to keep your place" >&2
        fi
        exit 75
    fi
done
rm -f "$ticket"

if [[ "$mode" == open ]]; then
    echo "$out"
    echo "sim-claim: you hold the simulator; release it with device_close (shutdown:false) as soon as you're done." >&2
    exit 0
fi

being_watched() { pgrep -x "Simulator|Device Hub" >/dev/null || pgrep -f serve-sim >/dev/null; }

release() {
    local shutdown=()
    # Only strays can be here: nothing else runs tests while this holds the lock.
    if has_files "$HOME/Library/Developer/XCTestDevices"; then
        echo "sim-claim: deleting simulator clones" >&2
        "$xcrun" simctl --set testing delete all >/dev/null 2>&1 || true
    fi
    if [[ -f "$booted_by_tests" ]] && ! has_files "$queue" && ! being_watched; then
        shutdown=(--shutdown)
        rm -f "$booted_by_tests"
    fi
    drop_claim "$session" "${shutdown[@]}" || true
}

# Reads a pipe that this script and the command hold open: it closes when both are gone.
watch_run() {
    trap '' HUP INT TERM
    local result
    while true; do
        result=0
        read -r -t 300 || result=$?
        (( result > 128 )) || break
        # Any command counts as activity, so this keeps the idle expiry away from a long run.
        if [[ "$(ad appstate --session "$session" --json 2>&1)" == *SESSION_IDLE_EXPIRED* ]] &&
            ! ad open --platform ios --udid "$udid" --session "$session" --json >/dev/null 2>&1; then
            echo "sim-claim: claim expired and another session took the simulator" >&2
        fi
    done
    # Whatever kills this run's group or children must not interrupt the release, so it gets its own
    # group and no parent. It keeps the lock, and cat waits for it.
    ( set -m; release & ) | cat >/dev/null
}

echo "sim-claim: holding $udid as $session" >&2
exec 8> >(watch_run >/dev/null)
watcher=$!

command=("$@")
if [[ "$mode" == test ]]; then
    command+=(-destination "platform=iOS Simulator,id=$udid" -parallel-testing-enabled NO test-without-building)
fi
for index in "${!command[@]}"; do
    # Clones are never allowed, whatever the caller asks for.
    if [[ "${command[index]}" == -parallel-testing-enabled ]]; then command[index + 1]=NO; fi
done

SIM_CLAIM_UDID="$udid" "${command[@]}" <&0 &
command_pid=$!
trap 'kill -TERM "$command_pid" 2>/dev/null || true' HUP INT TERM
status=0
wait "$command_pid" || status=$?
while kill -0 "$command_pid" 2>/dev/null; do
    status=0
    wait "$command_pid" || status=$?
done
echo finished >&8
wait "$watcher" || true
exit "$status"
