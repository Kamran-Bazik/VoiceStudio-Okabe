# VoiceStudio-Okabe

This is an **unofficial** Windows build of [VoiceStudio](https://github.com/debpalash/VoiceStudio) by Palash Debnath and its contributors. "VoiceStudio" is the upstream project's name; this repo is not affiliated with it. VoiceStudio is licensed under AGPL-3.0, and this build is AGPL-3.0 too. The full source is upstream at the commit below, plus the patch in this repo.

This repo holds only these things:

- `okabe/apply.sh`: the patch;
- `okabe/locks/`: the hash locks for the optional engines (`out/`), the list they are made from (`targets.json`) and the script that makes and checks them (`make_locks.py`);
- `.github/workflows/okabe-build.yml`: the build;
- `.github/workflows/okabe-locks.yml`: makes the locks on GitHub's Windows runner, dry-runs every one with `--require-hashes`, and test-installs three of them;
- this README.

The workflow fetches upstream at a fixed commit, checks that commit's hash, applies the patch and builds on GitHub's Windows runner. It uses actions pinned by commit and no caches.

| | |
|---|---|
| Upstream commit | `8f567641a2dfb06ee12b67600055dd961a4e2a32` (v0.6.2) |
| Outputs | NSIS installer and a portable zip of `win-unpacked`, with `SHA256SUMS.txt` |

## What the patch changes

1. **Update check off.** The app never contacts the release feed.
2. **Telemetry off.** The Supermetry site id is removed, so the opt-in usage analytics and the opt-in error reports have no destination. The build also has no ingest keys.
3. **GitHub star-count request off.**
4. **Hugging Face only by default.** Models come from huggingface.co. The `hf-mirror.com` race runs only if you pick Auto in Settings → Network.
5. **No automatic third-party mirrors during the first-run install.** Region "auto" acts as "global", so the app does not probe or fall back to `gh-proxy.com` or `mirrors.aliyun.com`. You can still pick a region by hand.

6. **Optional engines install only from hash locks.** The one-click install of every optional engine (IndexTTS2, MOSS-TTS v1.5, Confucius4-TTS, ACE Music, MOSS-SoundEffect, Supertonic 3, Pocket TTS, VoxCPM2, Qwen3-TTS, MOSS-TTS-Nano, CosyVoice, Cohere Transcribe) runs `uv pip install --require-hashes --no-deps -r <lock>` from `backend/okabe_locks`, then installs the engine's own source (fetched at upstream's pinned commit) with `--no-deps`. An engine or host with no lock (dots.tts, Ming-3.0-tts, non-Windows, MOSS-SoundEffect on a CPU host) gets a clear "disabled in this Okabe build" message.
7. **MOSS-TTS-Nano runs model-repo code only from audited commits:** `OpenMOSS-Team/MOSS-TTS-Nano` at `06763950eac213fec40672af7aed85b025716a59` and `OpenMOSS-Team/MOSS-Audio-Tokenizer-Nano` at `6aa02b01e445cc585582cf0ba480bc3ea6c8dd68`.
8. **IndexTTS2 never switches to ModelScope or hf-mirror.com** after its network probe (`USE_MODELSCOPE=false`).
9. **Confucius4-TTS downloads its checkpoints at fixed commits** (`netease-youdao/Confucius4-TTS` `36b10dd6…`, `funasr/campplus` `e4b6ede7…`); one of them is a pickle.
10. **SoniTranslate install is disabled.** It clones an unpinned GitHub HEAD, so it cannot be locked.
11. **The "bootstrap a venv for your own clone" paths are disabled** for IndexTTS, Confucius4, dots.tts, Ming and MOSS-TTS v1.5, because they install unhashed packages. Use the one-click install.
12. **The deep-translator install uses a hash lock** too.

**Limits.** Packages that only ship a source archive (listed in `okabe/locks/out/report.md`, e.g. `openai-whisper`, `jieba`) are built at install time; the archive is hash-checked, its build tools are not. Some auxiliary model downloads inside engines still follow the model repo's main branch (IndexTTS2's w2v-bert/campplus/BigVGAN, Confucius4's w2v-bert/BigVGAN).

## Notes

- **The build is not code-signed,** so Windows SmartScreen will warn.
- **On first run the app downloads things,** as upstream does:
  - Python and its hash-locked packages from PyPI and PyTorch, which can be several GB;
  - models from Hugging Face, when you choose an engine.
