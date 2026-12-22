#!/bin/sh
# Okabe patches for VoiceStudio 0.6.2 (upstream 8f567641). Run from the root of the upstream tree.
# Each patch checks that its anchor exists, so a changed upstream file stops the build instead of being skipped.
set -eu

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
EOF

echo "okabe patches applied"
