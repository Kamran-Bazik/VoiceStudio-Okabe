#!/bin/sh
# Okabe patches for VoiceStudio 0.6.2 (upstream 8f567641). Run from the root of the upstream tree.
# Each patch checks that its anchor exists, so a changed upstream file stops the build instead of being skipped.
set -eu
OKABE_DIR="$(cd "$(dirname "$0")" && pwd)"
export OKABE_DIR

"${PY:-python3}" - <<'EOF'
import json, re

def patch(path, old, new, count=1):
    s = open(path, encoding="utf-8", newline="").read()
    if "\r\n" in s:  # a Windows checkout may have CRLF line ends
        old, new = old.replace("\n", "\r\n"), new.replace("\n", "\r\n")
    n = s.count(old)
    assert n == count, f"{path}: expected {count} match(es), found {n}: {old[:60]!r}"
    open(path, "w", encoding="utf-8", newline="").write(s.replace(old, new))
    print(f"patched {path}")

# 1. Update check off: both gates treat the updater as disabled (same path as VOICESTUDIO_DISABLE_UPDATER=1).
patch("electron/src/main/distribution.ts",
      "disabledByEnvironment = process.env.VOICESTUDIO_DISABLE_UPDATER === '1',",
      "disabledByEnvironment = true, // okabe: updates off",
      count=2)

# 2. Telemetry off: no Supermetry site, so opt-in analytics and error reports have no destination.
p = "config/analytics.json"
d = json.load(open(p, encoding="utf-8"))
assert "site" in d and d["site"], "analytics.json: site not found"
d["site"] = ""
open(p, "w", encoding="utf-8", newline="\n").write(json.dumps(d, indent=2) + "\n")
print(f"patched {p}")

# 3. GitHub star count fetch off.
patch("electron/src/renderer/src/components/app-shell/github-star.tsx",
      "enabled: import.meta.env.VITE_PREVIEW_OFFLINE !== '1',",
      "enabled: false, // okabe: no star-count request")

# 4. Hugging Face: manual (huggingface.co) unless the user picks Auto in Settings; no hf-mirror.com race by default.
patch("backend/services/endpoint_race.py",
      '        return "manual"\n    return "auto"\n\n\ndef set_mode_pref',
      '        return "manual"\n'
      '    # okabe: race hf-mirror.com only when the user picked Auto in Settings.\n'
      '    try:\n'
      '        from core import prefs\n'
      '\n'
      '        if str(prefs.get(_MODE_PREF, "") or "").strip().lower() == "auto":\n'
      '            return "auto"\n'
      '    except Exception:\n'
      '        pass\n'
      '    return "manual"\n\n\ndef set_mode_pref')

# 5. Runtime install: region "auto" means "global" (no gh-proxy.com / mirrors.aliyun.com probe or fallback).
patch("electron/src/main/runtime-project.ts",
      "  downloads: MirrorReporter = {},\n): Promise<void> {\n  signal.throwIfAborted();\n  await primeTorchVariantProbe();",
      "  downloads: MirrorReporter = {},\n): Promise<void> {\n  if (region === 'auto') region = 'global'; // okabe: no automatic third-party mirrors\n"
      "  signal.throwIfAborted();\n  await primeTorchVariantProbe();")

# ---- Optional engines (audited 2026-12-22) ------------------------------------------------------
import os, shutil

UPSTREAM_SHA = "8f567641a2dfb06ee12b67600055dd961a4e2a32"
NANO_REVS = {  # audited Hugging Face commits (code + config read; weights not downloaded by us)
    "OpenMOSS-Team/MOSS-TTS-Nano": "06763950eac213fec40672af7aed85b025716a59",
    "OpenMOSS-Team/MOSS-Audio-Tokenizer-Nano": "6aa02b01e445cc585582cf0ba480bc3ea6c8dd68",
}

# 6. Ship the hash locks (okabe/locks/out, made by the okabe-locks workflow) as backend/okabe_locks.
locks_src = os.path.join(os.environ["OKABE_DIR"], "locks", "out")
manifest = json.load(open(os.path.join(locks_src, "manifest.json"), encoding="utf-8"))
assert manifest["upstream_sha"] == UPSTREAM_SHA, "locks were made for another upstream commit"
for engine, variants in manifest["engines"].items():
    for variant, e in variants.items():
        body = open(os.path.join(locks_src, e["lock"]), encoding="utf-8").read()
        assert "--hash=sha256:" in body and "\n-e " not in body, f"bad lock {e['lock']}"
os.makedirs("backend/okabe_locks", exist_ok=False)
for name in os.listdir(locks_src):
    if name.endswith((".txt", ".json", ".md")):
        shutil.copy2(os.path.join(locks_src, name), os.path.join("backend/okabe_locks", name))
print(f"copied {len(os.listdir('backend/okabe_locks'))} lock files to backend/okabe_locks")

# 7. Sidecar installs: only from our hash locks (--require-hashes --no-deps), the engine itself with
#    --no-deps; no lock for this engine/host (or not Windows x64) = clear refusal.
patch("backend/services/sidecar_install.py",
      'def _step_install_deps(spec: SidecarSpec, job: dict) -> None:\n',
      '_OKABE_LOCKS = Path(__file__).resolve().parents[1] / "okabe_locks"\n'
      '\n'
      '\n'
      'def _okabe_lock_args(spec: SidecarSpec) -> dict:\n'
      '    """okabe: uv arguments for this engine\'s hash lock, or a clear refusal."""\n'
      '    if sys.platform != "win32" or platform.machine().lower() not in ("amd64", "x86_64"):\n'
      '        raise _StepError(\n'
      '            f"{spec.display_name} is disabled in this Okabe build: engines install only from "\n'
      '            "hash locks made for Windows x64.",\n'
      '            "Use the Windows x64 build of VoiceStudio Okabe.",\n'
      '        )\n'
      '    try:\n'
      '        manifest = json.loads((_OKABE_LOCKS / "manifest.json").read_text(encoding="utf-8"))\n'
      '    except (OSError, ValueError) as exc:\n'
      '        raise _StepError(\n'
      '            "Okabe build: the engine hash locks (okabe_locks/manifest.json) are missing.",\n'
      '            "Reinstall VoiceStudio Okabe.",\n'
      '        ) from exc\n'
      '    variants = manifest.get("engines", {}).get(spec.engine_id) or {}\n'
      '    want = "cuda" if _host_family() == "cuda" else "cpu"\n'
      '    entry = variants.get(want) or variants.get("any")\n'
      '    if entry is None:\n'
      '        raise _StepError(\n'
      '            f"{spec.display_name} is disabled in this Okabe build: it has no audited hash lock "\n'
      '            f"for a {want.upper()} Windows host.",\n'
      '            "See VoiceStudio.md (Optional engines) in the build notes.",\n'
      '        )\n'
      '    args = ["--require-hashes", "--no-deps", "-r", str(_OKABE_LOCKS / entry["lock"])]\n'
      '    for url in entry.get("index_urls") or ():\n'
      '        args += ["--extra-index-url", url]\n'
      '    if entry.get("index_urls"):\n'
      '        args += ["--index-strategy", "unsafe-best-match"]\n'
      '    args += list(entry.get("args") or ())\n'
      '    return {"args": args, "editable": entry.get("editable")}\n'
      '\n'
      '\n'
      'def _step_install_deps(spec: SidecarSpec, job: dict) -> None:\n')
patch("backend/services/sidecar_install.py",
      '    target = [_expand(arg, checkout) for arg in spec.install_args]\n'
      '    if spec.engine_id == "dots-tts":\n'
      '        from engines.dots_tts.install import compatible_constraints\n'
      '        constraint = compatible_constraints(checkout / "constraints" / "recommended.txt")\n'
      '        target[target.index("-c") + 1] = constraint.resolve().as_uri()\n'
      '    rocm_args = _spec_rocm_torch_args(spec)\n'
      '    if rocm_args is not None:\n'
      '        target += rocm_args\n'
      '    elif spec.torch_pins:\n'
      '        target += _torch_pin_args(spec)\n'
      '    elif spec.cpu_torch_index:\n'
      '        from core.torch_indexes import UV_PIP_CPU_ARGS\n'
      '        target += list(UV_PIP_CPU_ARGS)\n'
      '    elif spec.uses_cuda_index and _host_family() == "cuda":\n'
      '        from core.torch_indexes import UV_PIP_CU128_ARGS\n'
      '        target += list(UV_PIP_CU128_ARGS)\n'
      '    # Always `--python <this engine\'s venv>`: the install can only ever land in\n'
      '    # the venv this engine owns, never the app\'s interpreter.\n'
      '    job.pop("_last_run_output", None)\n'
      '    argv = [uv, "pip", "install", "--python", str(py), *target]\n'
      '    env = uv_subprocess_env(Path(get_engines_dir(DATA_DIR)))\n'
      '    rc = _run_uv_install_with_stall_retry(job, argv, env)\n'
      '    if rc != 0:\n',
      '    # okabe: every dependency from our hash lock (--require-hashes --no-deps), then the\n'
      '    # engine itself with --no-deps and no build isolation (its build backend is in the lock).\n'
      '    okabe = _okabe_lock_args(spec)\n'
      '    # Always `--python <this engine\'s venv>`: the install can only ever land in\n'
      '    # the venv this engine owns, never the app\'s interpreter.\n'
      '    job.pop("_last_run_output", None)\n'
      '    argv = [uv, "pip", "install", "--python", str(py), *okabe["args"]]\n'
      '    env = uv_subprocess_env(Path(get_engines_dir(DATA_DIR)))\n'
      '    rc = _run_uv_install_with_stall_retry(job, argv, env)\n'
      '    if rc == 0 and okabe["editable"]:\n'
      '        job.pop("_last_run_output", None)\n'
      '        argv = [uv, "pip", "install", "--python", str(py), "--no-deps", "--no-build-isolation",\n'
      '                "-e", _expand(okabe["editable"], checkout)]\n'
      '        rc = _run_uv_install_with_stall_retry(job, argv, env)\n'
      '    if rc != 0:\n')

# 8. MOSS-TTS-Nano runs code from its model repo (trust_remote_code): load the audited commits only.
patch("backend/engines/moss_tts_nano_subprocess/main.py",
      '        service = NanoTTSService(\n'
      '            checkpoint_path=os.environ.get("OMNIVOICE_MOSS_TTS_MODEL", DEFAULT_CHECKPOINT_PATH),\n'
      '            audio_tokenizer_path=os.environ.get(\n'
      '                "OMNIVOICE_MOSS_TTS_TOKENIZER", DEFAULT_AUDIO_TOKENIZER_PATH\n'
      '            ),\n',
      '        # okabe: the default model and tokenizer come from audited Hugging Face commits only.\n'
      '        _okabe_revs = ' + repr(NANO_REVS) + '\n'
      '        _okabe_ckpt = os.environ.get("OMNIVOICE_MOSS_TTS_MODEL", DEFAULT_CHECKPOINT_PATH)\n'
      '        _okabe_tok = os.environ.get("OMNIVOICE_MOSS_TTS_TOKENIZER", DEFAULT_AUDIO_TOKENIZER_PATH)\n'
      '        from huggingface_hub import snapshot_download  # noqa: PLC0415\n'
      '        if _okabe_ckpt in _okabe_revs:\n'
      '            _okabe_ckpt = snapshot_download(_okabe_ckpt, revision=_okabe_revs[_okabe_ckpt])\n'
      '        if _okabe_tok in _okabe_revs:\n'
      '            _okabe_tok = snapshot_download(_okabe_tok, revision=_okabe_revs[_okabe_tok])\n'
      '        service = NanoTTSService(\n'
      '            checkpoint_path=_okabe_ckpt,\n'
      '            audio_tokenizer_path=_okabe_tok,\n')
patch("backend/services/tts_backend.py",
      '            lambda: model_cls.from_pretrained(checkpoint, trust_remote_code=True),\n'
      '            "MOSS-TTS-Nano",\n',
      '            lambda: model_cls.from_pretrained(\n'
      '                checkpoint, trust_remote_code=True,\n'
      '                # okabe: audited commit for the default checkpoint (pins its remote code too)\n'
      '                revision=' + repr(NANO_REVS) + '.get(checkpoint),\n'
      '            ),\n'
      '            "MOSS-TTS-Nano",\n')

# 9. IndexTTS2: never switch to ModelScope / hf-mirror.com after a network probe.
patch("backend/engines/indextts/main.py",
      "import ntpath\nimport os\n",
      "import ntpath\nimport os\n\n"
      "os.environ[\"USE_MODELSCOPE\"] = \"false\"  # okabe: no modelscope.cn / hf-mirror.com switch\n")

# 10. Confucius4-TTS: its hf_hub_download calls (one checkpoint is a pickle) use audited commits.
patch("backend/engines/confucius4/main.py",
      "    from confuciustts.cli.inference import ConfuciusTTS  # type: ignore[import-not-found]\n",
      "    from confuciustts.cli.inference import ConfuciusTTS  # type: ignore[import-not-found]\n"
      "    import confuciustts.cli.inference as _okabe_inf  # type: ignore[import-not-found]\n"
      "\n"
      "    if not getattr(_okabe_inf, \"_okabe_pinned\", False):  # okabe: audited model commits\n"
      "        _okabe_dl = _okabe_inf.hf_hub_download\n"
      "        _okabe_revs = {\n"
      "            \"netease-youdao/Confucius4-TTS\": \"36b10dd6ff5026e333123bda5f6366de27c8b7a1\",\n"
      "            \"funasr/campplus\": \"e4b6ede7ce16997aff4ae69fbca1f0175e2afede\",\n"
      "        }\n"
      "\n"
      "        def _okabe_hf_hub_download(repo_id, *args, **kwargs):\n"
      "            if repo_id in _okabe_revs:\n"
      "                kwargs.setdefault(\"revision\", _okabe_revs[repo_id])\n"
      "            return _okabe_dl(repo_id, *args, **kwargs)\n"
      "\n"
      "        _okabe_inf.hf_hub_download = _okabe_hf_hub_download\n"
      "        _okabe_inf._okabe_pinned = True\n")

# 11. SoniTranslate clones an unpinned GitHub HEAD and pip-installs it unhashed: disabled.
patch("backend/services/sonitranslate.py",
      'async def install(progress_callback=None) -> dict:\n',
      'async def install(progress_callback=None) -> dict:\n'
      '    raise RuntimeError(\n'
      '        "SoniTranslate is disabled in this Okabe build: it installs an unpinned GitHub HEAD "\n'
      '        "with unhashed packages, so it cannot be locked."\n'
      '    )\n')

# 12. The older "bootstrap a venv for your own clone" paths install unhashed: disabled
#     (the one-click sidecar install above is the locked way to get these engines).
for mod, arg in (("indextts", "indextts_clone"), ("confucius4", "clone_dir"), ("dots_tts", "clone_dir"),
                 ("ming_tts", "clone_dir"), ("moss_tts_v15", "clone_dir")):
    patch(f"backend/engines/{mod}/bootstrap.py",
          f"def _bootstrap_engines_venv({arg}: Path) -> Path:\n",
          f"def _bootstrap_engines_venv({arg}: Path) -> Path:\n"
          f"    raise RuntimeError(\n"
          f"        \"Disabled in this Okabe build: this path installs unhashed packages. \"\n"
          f"        \"Use the one-click install in the Model Catalogue (hash-locked) instead.\"\n"
          f"    )\n")

# 13. Translation engine install (deep_translator into the app's env): from our hash lock only.
patch("backend/api/routers/engines.py",
      '    rc, out = await translation_engines.run_pip(["install", pkg])\n',
      '    # okabe: install only from the hash lock shipped with this build.\n'
      '    from pathlib import Path as _OkabePath\n'
      '    _okabe_lock = (_OkabePath(__file__).resolve().parents[2] / "okabe_locks"\n'
      '                   / f"translation-{pkg.replace(\'_\', \'-\')}__any.txt")\n'
      '    if not _okabe_lock.is_file():\n'
      '        raise HTTPException(status_code=409,\n'
      '                            detail=f"{pkg} is disabled in this Okabe build: no audited hash lock.")\n'
      '    rc, out = await translation_engines.run_pip(\n'
      '        ["install", "--require-hashes", "--no-deps", "-r", str(_okabe_lock)])\n')
EOF

echo "okabe patches applied"
