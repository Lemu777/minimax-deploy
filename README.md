# minimax-deploy

One-command deployment of **MiniMax-H3-Uncensored Q4_K_M** (text-to-video + audio generation, running on **stable-diffusion.cpp**) on Moore Threads **MTT S4000 (MUSA)** GPU servers — from nothing but an SSH account. **Versions pinned**, boot-autostart, async HTTP job API made public through platform port-map / `ssh -R` / frp.

```
public ──► :6006  sd_server.py ── POST /v1/videos/generations ──► single-flight queue
                  GET /jobs/<id> · /files/<name> · /health         │ subprocess
                                                                   ▼
                                            sd-cli --mode vid_gen  (sd.cpp @ ee620760)
                                            DiT 10.6G (MUSA) · TE 14G (CPU)
                                            video VAE 4.9G · audio VAE 0.6G
```

## Pinned versions (do not float)

| Component | Lock |
| --- | --- |
| Model repo | `MobiusDevelopment/MiniMax-H3-Uncensored-Q4_K_M` @ `8fac344e` (2026-12-07, 4 files ≈ 30 GB) |
| Engine | `leejet/stable-diffusion.cpp` @ `ee620760` |
| Upstream provenance | DiT: leejet/MiniMax-H3-GGUF@eee1dd2f · TE: webmp3/Sakura@50c85ff5 · VAEs: unsloth@babc040e (bundle README: files unchanged) |

Changing versions = edit the two SHAs at the top of `prepare.sh`, then re-verify.

## Quickstart

```bash
git clone https://github.com/Lemu777/minimax-deploy.git && cd minimax-deploy
sudo apt install sshpass                       # local only

bash scripts/deploy.sh <host> <port> <user> <pass> prepare   # cardless (cheap): deps + 30GB download + build attempt
bash scripts/deploy.sh <host> <port> <user> <pass> serve     # carded: finish build -> sd_server -> tunnel -> smoke
bash scripts/deploy.sh <host> <port> <user> <pass> status
```

Two-phase cost trick: the cardless mode (~0.5 core, 2GB cgroup, no GPU billing) downloads the 30 GB bundle and attempts the build; the carded boot only finishes the build (`-j8`, MUSA backend with automatic CPU fallback) and starts serving. Idempotent + resumable via `state.json` (`preparing → downloading → building → prepared → serving`).

## API (async jobs — generation takes minutes)

```bash
curl <public>/v1/videos/generations -H 'Content-Type: application/json' \
  -d '{"prompt":"a red fox in snow","width":640,"height":384,"frames":25,"steps":4,"seed":null}'
# 202 {"job":"<id>","poll":"/jobs/<id>"}
curl <public>/jobs/<id>        # queued | running | done +url | failed +error
curl <public>/files/<name>     # fetch the .webm
curl <public>/health
```

Single-flight queue (one sd-cli at a time); optional `PROXY_KEY` (`x-api-key` / Bearer); param caps: width ≤1280, height ≤720, frames ≤241, steps ≤50. Tunnel modes: `platform` (provider maps 6006), `sshr` (your relay server), `frp`.

## Model-card facts & rules (must respect)

- ~20 GB VRAM for the diffusion stack; the 14 GB Sakura text encoder runs on CPU by design (`--backend te=cpu`). Baseline params: 25 frames · 4 steps · cfg 1.0.
- **Adults only. Never depict minors; never depict real people without their consent.** License: MiniMax H3 Community License — not licensed in the EU/UK/South Korea/US; products must show "MiniMax H3" in the interface.
- MUSA build failure auto-falls back to a CPU build (slower but functional; `backend=cpu` in `state.json`).

## Verification

```bash
bash -n scripts/remote/*.sh scripts/deploy.sh
python3 -m pytest tests/ -q    # 6 cases: argv matrix + fake-sd-cli end-to-end
```

## License

MIT (this repo). Model weights under the MiniMax H3 Community License — read `LICENSE`/`NOTICE` in the model repo before any use.
