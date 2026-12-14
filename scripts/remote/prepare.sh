#!/usr/bin/env bash
# prepare.sh — cardless full preparation for MiniMax-H3-Uncensored Q4_K_M
# (stable-diffusion.cpp video generation). Idempotent: every step checks its
# artifact first. VERSIONS ARE PINNED — do not "upgrade" them casually:
#   model repo  MobiusDevelopment/MiniMax-H3-Uncensored-Q4_K_M @ 8fac344e
#   engine      leejet/stable-diffusion.cpp          @ ee620760
# Cardless mode is ~0.5 CPU + 2GB cgroup: a -j2 build may OOM; that is EXPECTED
# and lands in state.json as building (serve.sh finishes it on the carded boot).
set -uo pipefail
ROOT=/root/autodl-tmp/minimax-deploy
STATE=$ROOT/state.json
LOG=$ROOT/logs/prepare.log
mkdir -p "$ROOT"/{scripts,logs,models,sd.cpp} "$ROOT/models/vae"
cd "$ROOT"

log() { echo "[$(date '+%F %T')] $*" | tee -a "$LOG"; }
setphase() { python3 - "$1" "$2" <<'PY'
import json,sys
p,f=sys.argv[1],sys.argv[2]
try: s=json.load(open("/root/autodl-tmp/minimax-deploy/state.json"))
except Exception: s={}
s["phase"]=p
if f: s.update(json.loads(f))
json.dump(s,open("/root/autodl-tmp/minimax-deploy/state.json","w"),indent=1)
PY
}
MODEL_SHA=8fac344efc87ffcf733ec1bf8ce47ef1c043315f
SDCPP_SHA=ee620760
DL_PARTS="${DL_PARTS:-16}"
BASE="https://hf-mirror.com/MobiusDevelopment/MiniMax-H3-Uncensored-Q4_K_M/resolve/$MODEL_SHA"

setphase preparing '{"model_sha":"'$MODEL_SHA'","sdcpp_sha":"'$SDCPP_SHA'"}'

# ---- 0. environment report -------------------------------------------------
log "cgroup mem: $(cat /sys/fs/cgroup/memory.max 2>/dev/null || echo n/a)  cpu: $(nproc)  disk-free: $(df -BG /root/autodl-tmp | awk 'NR==2{print $4}')"
[ -f /etc/network_turbo ] && . /etc/network_turbo || true   # AutoDL github acceleration

# ---- 1. python deps ---------------------------------------------------------
python3 -c "import aiohttp" 2>/dev/null || pip3 install -q -i https://mirror.sjtu.edu.cn/pypi/web/simple aiohttp || pip3 install -q aiohttp
log "deps: aiohttp $(python3 -c 'import aiohttp;print(aiohttp.__version__)' 2>/dev/null || echo MISSING)"

# ---- 2. model download: 4 pinned files, chunked resume ----------------------
FILES=(
  "Sakura-MiniMax-H3-TextEncoder-Uncensored-Q4_K_M-14.05GiB.gguf 15087586400"
  "minimax_h3_fl2va_pruned-Q4_K_M.gguf 11429695000"
  "vae/minimax_h3_video_vae_fp16.safetensors 5208660000"
  "vae/minimax_h3_audio_vae_fp32.safetensors 601500000"
)
setphase downloading '{"files_total":4}'
i=0
for entry in "${FILES[@]}"; do
    set -- $entry; name=$1; approx=$2
    out="$ROOT/models/$name"; mkdir -p "$(dirname "$out")"
    i=$((i+1)); setphase downloading "{\"files_done\":$((i-1)),\"current\":\"$name\"}"
    if [ -f "$out" ] && [ $(stat -c%s "$out") -gt $approx ]; then
        log "skip $name (exists)"; continue
    fi
    log "downloading $name"
    bash scripts/dl_model.sh "$BASE/$name" "$out" "$DL_PARTS" >>"$LOG" 2>&1 \
        || { log "DL FAIL $name"; setphase failed "{\"error\":\"download $name\"}"; exit 1; }
done
setphase downloading '{"files_done":4}'
log "model files complete (~30 GiB)"

# ---- 3. engine: stable-diffusion.cpp @ pinned commit ------------------------
if [ ! -d sd.cpp/.git ]; then
    git clone -q https://github.com/leejet/stable-diffusion.cpp sd.cpp || \
        { log "clone FAIL"; setphase failed '{"error":"clone sd.cpp"}'; exit 1; }
fi
git -C sd.cpp fetch -q origin 2>/dev/null || true
CUR=$(git -C sd.cpp rev-parse --short HEAD 2>/dev/null)
[ "$CUR" != "$SDCPP_SHA" ] && git -C sd.cpp checkout -q "$SDCPP_SHA" 2>/dev/null
log "sd.cpp @ $(git -C sd.cpp rev-parse --short HEAD)"

# ---- 4. build attempt: MUSA backend, low parallelism + swap -----------------
if [ ! -x sd.cpp/build/bin/sd ]; then
    setphase building '{"jobs":2}'
    SWAP_OK=no
    if [ ! -c /root/autodl-tmp/swapfile ] && fallocate -l 2G /root/autodl-tmp/swapfile 2>/dev/null && mkswap /root/autodl-tmp/swapfile >/dev/null 2>&1 && swapon /root/autodl-tmp/swapfile 2>/dev/null; then
        SWAP_OK=yes
    fi
    log "build attempt: jobs=2 swap=$SWAP_OK backend=musa"
    cmake -B sd.cpp/build -S sd.cpp -DGGML_MUSA=1 -DSD_BUILD_TESTS=OFF \
        -DCMAKE_BUILD_TYPE=Release >>"$LOG" 2>&1
    if cmake --build sd.cpp/build --config Release -j2 >>"$LOG" 2>&1 && [ -x sd.cpp/build/bin/sd ]; then
        log "cardless build OK (musa)"
        setphase prepared '{"build_ok":true,"backend":"musa"}'
    else
        log "cardless build failed (expected OOM path) — serve.sh will rebuild at -j8"
        setphase building '{"build_ok":false}'
    fi
else
    log "sd binary exists, skip build"
    setphase prepared '{"build_ok":true}'
fi

# ---- 5. boot autostart: cron @reboot + platform boot script -----------------
cat > "$ROOT/onboot.sh" <<EOF
#!/usr/bin/env bash
cd $ROOT && nohup bash scripts/serve.sh >>logs/onboot.log 2>&1 &
EOF
chmod +x "$ROOT/onboot.sh"
( crontab -l 2>/dev/null | grep -v "$ROOT/onboot.sh"; \
  echo "@reboot bash $ROOT/onboot.sh" ) | crontab - 2>/dev/null \
  && ( command -v service >/dev/null && service cron start >/dev/null 2>&1 || true ) \
  && log "@reboot cron installed" \
  || log "cron unavailable — paste 'bash $ROOT/onboot.sh' into the platform boot-script field"

# ---- 6. done ----------------------------------------------------------------
python3 -c "import json;s=json.load(open('$STATE'));print('FINAL',s.get('phase'),s.get('build_ok'))"
