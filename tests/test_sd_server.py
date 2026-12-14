import importlib.util
import json
import os
import pathlib
import sys
import time
import types

import aiohttp
from aiohttp import web

HERE = pathlib.Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location(
    "sdserver", HERE.parent / "scripts" / "remote" / "sd_server.py")
sd = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sd)


def run(coro):
    return __import__("asyncio").run(coro)


import socket


def _free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


# ---------------------------------------------------------------------------
# build_sd_cli_args matrix (pure)
# ---------------------------------------------------------------------------

def _base_args():
    return sd.build_sd_cli_args({"prompt": "a cat"})


def test_defaults():
    a = _base_args()
    assert a[a.index("--width") + 1] == "640"
    assert a[a.index("--height") + 1] == "384"
    assert a[a.index("--video-frames") + 1] == "25"
    assert a[a.index("--steps") + 1] == "4"
    assert "--diffusion-fa" in a and "te=cpu" in a


def test_pinned_model_paths_in_argv():
    a = _base_args()
    assert a[a.index("--diffusion-model") + 1].endswith(
        "minimax_h3_fl2va_pruned-Q4_K_M.gguf")
    assert a[a.index("--llm") + 1].endswith(
        "Sakura-MiniMax-H3-TextEncoder-Uncensored-Q4_K_M-14.05GiB.gguf")
    assert a[a.index("--vae") + 1].endswith("video_vae_fp16.safetensors")
    assert a[a.index("--audio-vae") + 1].endswith("audio_vae_fp32.safetensors")


def test_overrides_and_seed():
    a = sd.build_sd_cli_args({"prompt": "x", "width": 9999, "height": 100,
                              "frames": 999, "steps": 999,
                              "cfg_scale": 2.5, "seed": 42})
    assert a[a.index("--width") + 1] == "1280"          # clamped
    assert a[a.index("--height") + 1] == "100"
    assert a[a.index("--video-frames") + 1] == "241"    # clamped
    assert a[a.index("--steps") + 1] == "50"            # clamped
    assert a[a.index("--cfg-scale") + 1] == "2.5"
    assert a[a.index("--seed") + 1] == "42"


def test_empty_prompt_rejected():
    try:
        sd.build_sd_cli_args({"prompt": "  "})
        assert False, "should raise"
    except ValueError:
        pass


# ---------------------------------------------------------------------------
# end-to-end with a fake sd-cli (subprocess stub)
# ---------------------------------------------------------------------------

def _fake_sd_bin(tmp_path):
    """A shell script standing in for sd-cli: writes the output file."""
    bin_ = tmp_path / "fake_sd.sh"
    bin_.write_text("#!/bin/sh\nout=$(echo \"$@\" | grep -oE '[^ ]+\\.webm')\n"
                    "echo fake > \"${out:-/tmp/fallback.webm}\"\n")
    bin_.chmod(0o755)
    return str(bin_)


def test_generate_e2e(tmp_path, monkeypatch):
    sd.SD_BIN = _fake_sd_bin(tmp_path)
    sd.ROOT = tmp_path
    sd.OUTDIR = tmp_path / "outputs"
    sd.MODELS = tmp_path

    async def _main():
        app = sd.build_app()
        runner = web.AppRunner(app)
        await runner.setup()
        site = web.TCPSite(runner, "127.0.0.1", _free_port())
        await site.start()
        port = site._port
        async with aiohttp.ClientSession() as s:
            async with s.post(
                f"http://127.0.0.1:{port}/v1/videos/generations",
                json={"prompt": "a cat", "frames": 25}) as r:
                assert r.status == 202
                job = (await r.json())["job"]
            for _ in range(50):
                async with s.get(f"http://127.0.0.1:{port}/jobs/{job}") as r:
                    st = await r.json()
                if st["status"] == "done":
                    break
                await __import__("asyncio").sleep(0.2)
            assert st["status"] == "done", st
            assert st["url"].startswith("/files/")
            async with s.get(f"http://127.0.0.1:{port}{st['url']}") as r:
                assert r.status == 200 and b"fake" in await r.read()
            async with s.get(f"http://127.0.0.1:{port}/jobs/nope") as r:
                assert r.status == 404
        await runner.cleanup()

    run(_main())


def test_bad_request_400(tmp_path):
    sd.OUTDIR = tmp_path / "outputs"

    async def _main():
        app = sd.build_app()
        runner = web.AppRunner(app)
        await runner.setup()
        site = web.TCPSite(runner, "127.0.0.1", _free_port())
        await site.start()
        async with aiohttp.ClientSession() as s:
            async with s.post(
                f"http://127.0.0.1:{site._port}/v1/videos/generations",
                json={"prompt": ""}) as r:
                assert r.status == 400
        await runner.cleanup()

    run(_main())
