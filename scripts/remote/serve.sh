#!/usr/bin/env bash
# serve.sh [platform|sshr|frp] [tunnel-args...] — carded-mode (有卡) full start.
# Builds stable-diffusion.cpp if the cardless attempt failed (MUSA backend,
# CPU fallback), starts sd_server.py (video generation API), brings up the
# public tunnel, smoke-tests /health. Idempotent: safe from onboot.sh.
set -uo pipefail

ROOT=/root/autodl-tmp/minimax-deploy
LOGS=$ROOT/logs
STATE=$ROOT/state.json
SRC=$ROOT/sd.cpp
BIN=$SRC/build/bin/sd
API_PORT=$([ "${MODE:-}" = platform ] && echo 6006 || echo 8083)

MODE="${1:-${TUNNEL_MODE:-platform}}"; shift || true
PROXY_KEY="${PROXY_KEY:-}"

mkdir -p "$LOGS" "$ROOT/outputs"
exec >>"$LOGS/serve.log" 2>&1
cd "$ROOT"
log() { echo "[$(date '+%F %T')] $*"; }
log "=== serve start (mode=$MODE) ==="

state_set() {
    python3 - "$STATE" "$1" "$2" <<'PY'
import json, os, sys, time
p, k, v = sys.argv[1], sys.argv[2], sys.argv[3]
d = json.load(open(p)) if os.path.exists(p) else {}
d[k] = v; d["updated_at"] = time.strftime("%F %T")
json.dump(d, open(p, "w"), indent=1)
PY
}

# ---- 1. GPU present? --------------------------------------------------------
mxs=$(mx-smi 2>&1 || true)
if ! echo "$mxs" | grep -qiE "MTT|S[0-9]{3,4}|GPU"; then
    log "FATAL: no MUSA GPU visible — switch instance to carded mode (有卡模式) first"
    echo "$mxs" | tail -3
    exit 2
fi
log "GPU ok: $(echo "$mxs" | grep -iE 'MTT|S[0-9]{3,4}' | head -1)"

# ---- 2. build if missing: MUSA first, CPU fallback ---------------------------
BACKEND=cpu
if [ -x "$BIN" ]; then
    BACKEND=${SAVED_BACKEND:-musa}
    grep -q GGML_MUSA "$SRC/build/CMakeCache.txt" 2>/dev/null && BACKEND=musa
else
    jobs=$(( $(nproc) > 8 ? 8 : $(nproc) ))
    log "building sd.cpp with -j$jobs (GGML_MUSA=1)"
    if cmake -S "$SRC" -B "$SRC/build" -DGGML_MUSA=1 -DSD_BUILD_TESTS=OFF \
             -DCMAKE_BUILD_TYPE=Release >>"$LOGS/build.log" 2>&1 \
       && cmake --build "$SRC/build" --config Release -j"$jobs" >>"$LOGS/build.log" 2>&1 \
       && [ -x "$BIN" ]; then
        BACKEND=musa
    else
        log "MUSA build failed — falling back to CPU build (works, slower)"
        rm -rf "$SRC/build"
        cmake -S "$SRC" -B "$SRC/build" -DSD_BUILD_TESTS=OFF \
              -DCMAKE_BUILD_TYPE=Release >>"$LOGS/build.log" 2>&1 \
            && cmake --build "$SRC/build" --config Release -j"$jobs" >>"$LOGS/build.log" 2>&1 \
            || { state_set build_ok false; log "FATAL: build failed"; exit 1; }
        BACKEND=cpu
    fi
    state_set build_ok true
    state_set backend "$BACKEND"
fi
log "sd binary ok (backend=$BACKEND)"

# ---- 3. sd_server.py ----------------------------------------------------------
if ! pgrep -f "sd_server.py" >/dev/null; then
    BACKEND=$BACKEND PORT=$([ "$MODE" = platform ] && echo 6006 || echo 8083) \
    PROXY_KEY="$PROXY_KEY" nohup python3 "$ROOT/scripts/sd_server.py" \
        >>"$LOGS/sd_server.log" 2>&1 &
    sleep 2
fi
curl -sf "http://127.0.0.1:${PORT:-$API_PORT}/health" >/dev/null 2>&1 \
    || { log "FATAL: sd_server failed"; tail -5 "$LOGS/sd_server.log"; exit 1; }
log "sd_server up on :${PORT:-$API_PORT}"

# ---- 4. public tunnel ----------------------------------------------------------
bash "$ROOT/scripts/tunnel.sh" "$MODE" "$@"

# ---- 5. smoke + state -----------------------------------------------------------
port=${PORT:-$API_PORT}
h=$(curl -sf "http://127.0.0.1:$port/health" || true)
log "health: $h"
state_set phase serving
state_set api_port "$port"
state_set tunnel_mode "$MODE"
state_set public_hint "$(python3 -c "import json;print(json.load(open('$STATE')).get('public_hint',''))" 2>/dev/null)"
log "=== serving === POST /v1/videos/generations (see public_hint in state.json)"
