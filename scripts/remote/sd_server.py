#!/usr/bin/env python3
"""sd_server.py — minimal HTTP front for sd-cli (MiniMax-H3 video generation).

POST /v1/videos/generations  {"prompt": "...", "width":640, "height":384,
        "frames":25, "steps":4, "cfg_scale":1.0, "seed":null}
      -> 202 {"job": id} ; GET /jobs/<id> -> status + result URL;
      GET /files/<name> -> the produced video; GET /health.
Single-flight queue (one sd-cli at a time — the GPU is the bottleneck).
Env: PORT (default 8083), SD_BIN (default <ROOT>/sd.cpp/build/bin/sd),
     MODELS_DIR, PROXY_KEY (optional x-api-key/Bearer auth).
Pure helper build_sd_cli_args() is unit-tested.
"""

import json
import os
import subprocess
import time
import uuid
from pathlib import Path

from aiohttp import ClientTimeout, web  # ClientTimeout unused; kept for parity

ROOT = Path(os.environ.get("ROOT", "/root/autodl-tmp/minimax-deploy"))
PORT = int(os.environ.get("PORT", "8083"))
SD_BIN = os.environ.get("SD_BIN", str(ROOT / "sd.cpp/build/bin/sd"))
MODELS = Path(os.environ.get("MODELS_DIR", str(ROOT / "models")))
PROXY_KEY = os.environ.get("PROXY_KEY", "")
OUTDIR = ROOT / "outputs"

TE = MODELS / "Sakura-MiniMax-H3-TextEncoder-Uncensored-Q4_K_M-14.05GiB.gguf"
DIT = MODELS / "minimax_h3_fl2va_pruned-Q4_K_M.gguf"
VVAE = MODELS / "vae/minimax_h3_video_vae_fp16.safetensors"
AVAE = MODELS / "vae/minimax_h3_audio_vae_fp32.safetensors"

JOBS = {}  # id -> {status, file, error, started, ended}


def build_sd_cli_args(req):
    """request dict -> sd-cli argv. Pure; validated here."""
    prompt = str(req.get("prompt") or "").strip()
    if not prompt:
        raise ValueError("prompt required")
    w = min(int(req.get("width", 640)), 1280)
    h = min(int(req.get("height", 384)), 720)
    frames = min(int(req.get("frames", 25)), 241)
    steps = min(int(req.get("steps", 4)), 50)
    cfg = float(req.get("cfg_scale", 1.0))
    argv = [
        SD_BIN, "--mode", "vid_gen",
        "--diffusion-model", str(DIT), "--llm", str(TE),
        "--vae", str(VVAE), "--audio-vae", str(AVAE),
        "--prompt", prompt,
        "--width", str(w), "--height", str(h),
        "--video-frames", str(frames), "--steps", str(steps),
        "--cfg-scale", str(cfg), "--diffusion-fa", "--backend", "te=cpu",
    ]
    if req.get("seed") is not None:
        argv += ["--seed", str(int(req["seed"]))]
    return argv


def _run_job(job_id, argv, out_path):
    JOBS[job_id]["status"] = "running"
    try:
        t0 = time.time()
        p = subprocess.run(argv, capture_output=True, text=True, timeout=3600)
        if p.returncode != 0 or not out_path.exists():
            JOBS[job_id].update(status="failed",
                                error=(p.stderr or p.stdout)[-800:])
        else:
            JOBS[job_id].update(status="done", file=out_path.name,
                                secs=round(time.time() - t0, 1))
    except Exception as e:
        JOBS[job_id].update(status="failed", error=str(e)[:800])


def _authorized(request):
    if not PROXY_KEY:
        return True
    key = request.headers.get("x-api-key", "")
    if not key:
        auth = request.headers.get("authorization", "")
        key = auth[7:] if auth.lower().startswith("bearer ") else ""
    return key == PROXY_KEY


def build_app():
    app = web.Application(client_max_size=1024 * 1024)
    OUTDIR.mkdir(parents=True, exist_ok=True)

    async def health(request):
        ok = Path(SD_BIN).exists() and TE.exists() and DIT.exists()
        return web.json_response({"status": "ok" if ok else "degraded",
                                  "sd_bin": Path(SD_BIN).exists(),
                                  "models": TE.exists() and DIT.exists(),
                                  "backend": os.environ.get("BACKEND", "musa"),
                                  "jobs_running":
                                      sum(1 for j in JOBS.values()
                                          if j["status"] == "running")})

    async def generate(request):
        if not _authorized(request):
            return web.json_response({"error": "invalid key"}, status=401)
        try:
            req = await request.json()
            argv = build_sd_cli_args(req)
        except Exception as e:
            return web.json_response({"error": str(e)}, status=400)
        job = uuid.uuid4().hex[:12]
        out = OUTDIR / f"{job}.webm"
        argv += ["--output", str(out)]
        JOBS[job] = {"status": "queued", "file": None, "error": None}
        import asyncio
        asyncio.get_event_loop().run_in_executor(
            None, _run_job, job, argv, out)
        return web.json_response({"job": job,
                                  "poll": f"/jobs/{job}"}, status=202)

    async def job_status(request):
        j = JOBS.get(request.match_info["id"])
        if not j:
            return web.json_response({"error": "unknown job"}, status=404)
        out = dict(j)
        if j.get("file"):
            out["url"] = f"/files/{j['file']}"
        return web.json_response(out)

    async def files(request):
        name = request.match_info["name"]
        path = (OUTDIR / name).resolve()
        if path.parent != OUTDIR.resolve() or not path.exists():
            raise web.HTTPNotFound
        return web.FileResponse(path)

    app.router.add_get("/health", health)
    app.router.add_post("/v1/videos/generations", generate)
    app.router.add_get("/jobs/{id}", job_status)
    app.router.add_get("/files/{name}", files)
    return app


if __name__ == "__main__":
    web.run_app(build_app(), host="0.0.0.0", port=PORT)
