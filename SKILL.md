---
name: minimax-deploy
description: "One-command deployment of MobiusDevelopment/MiniMax-H3-Uncensored-Q4_K_M (text-to-video+audio via stable-diffusion.cpp) on Moore Threads MTT S4000 MUSA GPU servers from an SSH account: pinned model/engine versions, cardless-mode preparation to save rental cost, boot autostart, async job HTTP API made public via platform port map / ssh -R / frp. Invoke when user asks to deploy or run MiniMax-H3 (uncensored video generation) on a rented GPU box, or wants cardless prep + auto-start video generation API."
---

# minimax-deploy · MUSA 一键部署 MiniMax-H3-Uncensored Q4_K_M（视频+音频生成）

## 何时用

用户提供 MTT S4000/MUSA 服务器的 SSH，要部署 **MiniMax-H3-Uncensored Q4_K_M**（text-to-video + audio，stable-diffusion.cpp 引擎），要求**版本锁死、无卡省钱准备、开机自启、公网 HTTP API**。

## 版本钉死（脚本已写死，勿随意"升级"）

| 组件 | 锁定版本 |
| --- | --- |
| 模型 repo | MobiusDevelopment/MiniMax-H3-Uncensored-Q4_K_M @ `8fac344e`（2026-12-07，4 文件 ~30GB） |
| 引擎 | leejet/stable-diffusion.cpp @ `ee620760` |
| 上游溯源 | DiT：leejet/MiniMax-H3-GGUF@eee1dd2f · TE：webmp3/Sakura@50c85ff5 · VAE：unsloth@babc040e（主 repo README 声明文件未改动） |

换版本 = 改 prepare.sh 顶部两个 SHA 并重新验证，不要用 main 漂移。

## 操作流（与 musa-llm-deploy 同构）

```bash
bash scripts/deploy.sh <host> <port> <user> <pass> prepare   # 无卡：30GB 下载+装依赖+编译尝试
bash scripts/deploy.sh <host> <port> <user> <pass> serve     # 有卡：补编译→sd_server→隧道→冒烟
bash scripts/deploy.sh <host> <port> <user> <pass> status
```

## API（异步任务制——视频生成是分钟级，非问答）

```bash
# 公网入口（platform 模式=6006；sshr/frp 模式=8083）
curl <public>/v1/videos/generations -H 'Content-Type: application/json' \
  -d '{"prompt":"...","width":640,"height":384,"frames":25,"steps":4,"seed":null}'
# -> 202 {"job":"<id>","poll":"/jobs/<id>"}
curl <public>/jobs/<id>      # queued/running/done + url
curl <public>/files/<name>   # 取回 .webm
curl <public>/health
```

单并发队列（GPU 是瓶颈）；`PROXY_KEY` 可选鉴权；参数上限 width≤1280、height≤720、frames≤241、steps≤50。

## 硬事实（来自模型卡）

- 总显存需求 ~20GB（S4000 48GB 充裕）；TextEncoder（14GB GGUF）官方指定 `--backend te=cpu` 走 CPU。
- 生成参数基线：`--video-frames 25 --steps 4 --cfg-scale 1.0`（少步数蒸馏风格，视频生成不是 LLM 的几十步）。
- **合规硬约束（模型卡 Rules，必须原样告知用户）**：仅限成年人；绝不生成未成年人相关内容；未经本人同意绝不生成真人形象。License 为 MiniMax H3 Community License，不覆盖欧盟/英国/韩国/美国，界面需展示 "MiniMax H3"。
- MUSA 编译失败时 serve.sh 自动回退 CPU 构建（能跑、慢），state.json 记 backend=cpu。

## 坑清单

1. 引擎是 **stable-diffusion.cpp** 不是 llama.cpp（MiniMax-H3 是视频 DiT+LLM TextEncoder 混合体，别拿 llama-server 起它）。
2. 4 个文件都要下（DiT 10.6G + TE 14G + 视频 VAE 4.9G + 音频 VAE 0.6G），缺 TE 或 VAE 直接起不来。
3. 无卡 2GB cgroup 下 -j2 编译 OOM 是预期路径：state=building，有卡首启 -j8 补完。
4. 视频生成耗时分钟级：API 用 202+轮询，不要同步等响应。
5. 其余（GFW 镜像、nohup+轮询、cron 双保险、pkill 锚定）与 musa-llm-deploy 相同，见其 SKILL。

## 自检

```bash
bash -n scripts/remote/*.sh scripts/deploy.sh
python3 -m pytest tests/ -q   # 6 用例：argv 矩阵×4 + fake sd-cli 端到端×2
```
