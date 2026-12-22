# VoiceStudio-Okabe

This is an **unofficial** Windows build of [VoiceStudio](https://github.com/debpalash/VoiceStudio) by Palash Debnath and its contributors. "VoiceStudio" is the upstream project's name; this repo is not affiliated with it. VoiceStudio is licensed under AGPL-3.0, and this build is AGPL-3.0 too. The full source is upstream at the commit below, plus the patch in this repo.

This repo holds only three things:

- `okabe/apply.sh`: the patch;
- `.github/workflows/okabe-build.yml`: the build;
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

## Notes

- **The build is not code-signed,** so Windows SmartScreen will warn.
- **On first run the app downloads things,** as upstream does:
  - Python and its hash-locked packages from PyPI and PyTorch, which can be several GB;
  - models from Hugging Face, when you choose an engine.
