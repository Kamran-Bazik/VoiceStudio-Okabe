"""Make (or check) the hash locks for VoiceStudio's optional engines, Windows x64.

  python make_locks.py compile --vs <upstream checkout> --out <dir>
  python make_locks.py check   --locks <dir>
  python make_locks.py trial   --locks <dir> --engine E --variant V --module M

compile: fetches each engine source at its pinned commit, checks that targets.json still
matches upstream's sidecar_install.py, runs `uv pip compile --generate-hashes` for
x86_64-pc-windows-msvc and the engine's Python, drops the editable line (the engine itself
is installed separately with --no-deps), and writes <engine>__<variant>.txt, manifest.json
and report.md (package counts, sdist-only packages).

check: for every lock in manifest.json, `uv pip install --dry-run --require-hashes --no-deps`
into a throwaway venv of the right Python, with the same index arguments the app will use.
trial: a real install of one lock (both uv calls the patched app makes) and an import.
Runs on the GitHub Windows runner only; nothing here is meant for the laptop.
"""
import argparse, io, json, os, re, shutil, subprocess, sys, tarfile, tempfile, urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
TARGETS = json.loads((HERE / "targets.json").read_text(encoding="utf-8"))
PLATFORM = "x86_64-pc-windows-msvc"


def run(cmd, **kw):
    print("+", " ".join(str(c) for c in cmd), flush=True)
    return subprocess.run([str(c) for c in cmd], check=True, **kw)


def index_args(t):
    args = []
    for name in t.get("indexes", []):
        args += ["--extra-index-url", TARGETS["indexes"][name]]
    if args:
        args += ["--index-strategy", "unsafe-best-match"]
    return args


def fetch_source(name, work):
    url = TARGETS["sources"][name]
    dest = work / name
    if dest.exists():
        return dest
    sha = re.search(r"/([0-9a-f]{40})\.tar\.gz$", url).group(1)
    data = urllib.request.urlopen(url, timeout=300).read()
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as tf:
        top = tf.getnames()[0].split("/")[0]
        assert top.endswith(sha), f"{name}: tarball top folder {top} is not at {sha}"
        tf.extractall(work, filter="data")
    (work / top).rename(dest)
    return dest


def main_env_constraints(vs, work):
    out = work / "main-env.txt"
    run(["uv", "export", "--frozen", "--no-hashes", "--no-dev", "--no-emit-project",
         "--no-emit-workspace", "--format", "requirements-txt", "-o", out], cwd=vs)
    keep = [l for l in out.read_text(encoding="utf-8").splitlines() if re.match(r"^[A-Za-z0-9_.\-]+==", l)]
    cons = work / "main-env-constraints.txt"
    cons.write_text("\n".join(keep) + "\n", encoding="utf-8")
    return cons


def pypi_wheel_status(name, version, py):
    """'wheel', 'sdist-only' or 'not-on-pypi' for Windows x64 + this Python."""
    if "+" in version:
        return "wheel"  # local builds (+cu128/+cpu) come from the PyTorch index as wheels
    try:
        d = json.load(urllib.request.urlopen(f"https://pypi.org/pypi/{name}/{version}/json", timeout=60))
    except Exception:
        return "not-on-pypi"
    tag = "cp" + py.replace(".", "")
    for u in d.get("urls", []):
        fn = u["filename"]
        if not fn.endswith(".whl"):
            continue
        if fn.endswith("-none-any.whl"):
            return "wheel"
        if "win_amd64" in fn and (tag in fn or "abi3" in fn or "-py3-" in fn):
            return "wheel"
    return "sdist-only"


def compile_all(vs, out):
    vs = Path(vs).resolve()
    out = Path(out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="okabe-locks-"))
    spec_text = (vs / "backend/services/sidecar_install.py").read_text(encoding="utf-8")
    head = subprocess.run(["git", "-C", vs, "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
    assert head == TARGETS["upstream_sha"], f"upstream checkout at {head}, targets.json is for {TARGETS['upstream_sha']}"
    manifest = {"upstream_sha": TARGETS["upstream_sha"], "platform": PLATFORM, "engines": {}}
    report = ["| Lock | Python | Packages | sdist-only (built at install, build deps not hash-checked) |", "|---|---|---|---|"]
    cons = None
    for t in TARGETS["targets"]:
        for needle in t.get("upstream_has", []):
            assert needle in spec_text, f"{t['engine']}: upstream sidecar_install.py no longer contains {needle!r}"
        src = fetch_source(t["source"], work) if t.get("source") else None
        lines = []
        for r in t["requirements"]:
            r = r.replace("{vs}", vs.as_posix())
            if src is not None:
                r = r.replace("{src}", src.as_posix())
            lines.append(r)
        lines += t.get("build", [])
        name = f"{t['engine']}__{t['variant']}.txt"
        req_in = work / (name + ".in")
        req_in.write_text("\n".join(lines) + "\n", encoding="utf-8")
        raw = work / name
        cmd = ["uv", "pip", "compile", req_in, "-o", raw, "--generate-hashes", "--no-header",
               "--python-version", t["python"], "--python-platform", PLATFORM, *index_args(t), *t.get("args", [])]
        if t.get("constraints") == "main-env":
            cons = cons or main_env_constraints(vs, work)
            cmd += ["-c", cons]
        run(cmd)
        text = raw.read_text(encoding="utf-8")
        kept, skip = [], False
        for line in text.splitlines():
            if line.startswith("-e "):
                skip = True  # the engine itself; installed later with --no-deps
                continue
            if skip and (line.startswith("    ") or line.startswith("\t")):
                continue
            skip = False
            if line.startswith(("--index-url", "--extra-index-url", "--find-links")):
                continue
            kept.append(line)
        pins = [re.match(r"^([A-Za-z0-9_.\-]+)==([^\s;\\]+)", l) for l in kept]
        pins = [(m.group(1), m.group(2)) for m in pins if m]
        sdist = [f"{n}=={v}" for n, v in pins if pypi_wheel_status(n, v, t["python"]) == "sdist-only"]
        header = [f"# okabe hash lock: {t['engine']} ({t['variant']}), Python {t['python']}, {PLATFORM}",
                  f"# upstream VoiceStudio {TARGETS['upstream_sha']}; source {TARGETS['sources'].get(t.get('source'), 'PyPI')}",
                  "# made by okabe/locks/make_locks.py with uv pip compile --generate-hashes; install with --require-hashes --no-deps",
                  f"# {len(pins)} packages; sdist-only: {', '.join(sdist) or 'none'}", ""]
        (out / name).write_text("\n".join(header + kept) + "\n", encoding="utf-8")
        entry = {"lock": name, "python": t["python"], "index_urls": [TARGETS["indexes"][i] for i in t.get("indexes", [])],
                 "args": t.get("args", []), "editable": t.get("editable"), "packages": len(pins), "sdist_only": sdist}
        manifest["engines"].setdefault(t["engine"], {})[t["variant"]] = entry
        report.append(f"| `{name}` | {t['python']} | {len(pins)} | {', '.join(sdist) or 'none'} |")
    (out / "manifest.json").write_text(json.dumps(manifest, indent=1) + "\n", encoding="utf-8")
    (out / "report.md").write_text("\n".join(report) + "\n", encoding="utf-8")
    print("\n".join(report))


def check_all(locks):
    locks = Path(locks).resolve()
    manifest = json.loads((locks / "manifest.json").read_text(encoding="utf-8"))
    work = Path(tempfile.mkdtemp(prefix="okabe-check-"))
    venvs = {}
    failed = []
    for engine, variants in manifest["engines"].items():
        for variant, e in variants.items():
            lock = locks / e["lock"]
            body = lock.read_text(encoding="utf-8")
            assert "--hash=sha256:" in body and "\n-e " not in body, f"{lock.name}: not a hash lock"
            py = e["python"]
            if py not in venvs:
                venvs[py] = work / f"venv{py}"
                run(["uv", "venv", "--python", py, venvs[py]])
            args = []
            for u in e["index_urls"]:
                args += ["--extra-index-url", u]
            if args:
                args += ["--index-strategy", "unsafe-best-match"]
            try:
                run(["uv", "pip", "install", "--dry-run", "--python", venvs[py], "--require-hashes", "--no-deps",
                     "-r", lock, *args, *e["args"]])
            except subprocess.CalledProcessError:
                failed.append(e["lock"])
    if failed:
        sys.exit("dry-run failed for: " + ", ".join(failed))
    print("all locks resolve with --require-hashes")


def trial(locks, engine, variant, module):
    """Real install of one small lock the way the patched app does it (two uv calls), then import."""
    locks = Path(locks).resolve()
    e = json.loads((locks / "manifest.json").read_text(encoding="utf-8"))["engines"][engine][variant]
    t = next(t for t in TARGETS["targets"] if t["engine"] == engine and t["variant"] == variant)
    work = Path(tempfile.mkdtemp(prefix="okabe-trial-"))
    checkout = fetch_source(t["source"], work) if t.get("source") else None
    venv = work / "venv"
    run(["uv", "venv", "--python", e["python"], venv])
    args = []
    for u in e["index_urls"]:
        args += ["--extra-index-url", u]
    if args:
        args += ["--index-strategy", "unsafe-best-match"]
    run(["uv", "pip", "install", "--python", venv, "--require-hashes", "--no-deps", "-r", locks / e["lock"], *args, *e["args"]])
    if e["editable"]:
        run(["uv", "pip", "install", "--python", venv, "--no-deps", "--no-build-isolation",
             "-e", e["editable"].replace("{checkout}", str(checkout))])
    py = venv / ("Scripts/python.exe" if os.name == "nt" else "bin/python")
    run([py, "-c", f"import {module}; print('import ok:', {module}.__name__)"], cwd=work)
    run(["uv", "pip", "check", "--python", venv])


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("mode", choices=["compile", "check", "trial"])
    ap.add_argument("--vs")
    ap.add_argument("--out")
    ap.add_argument("--locks")
    ap.add_argument("--engine")
    ap.add_argument("--variant")
    ap.add_argument("--module")
    a = ap.parse_args()
    if a.mode == "compile":
        compile_all(a.vs, a.out)
    elif a.mode == "check":
        check_all(a.locks)
    else:
        trial(a.locks, a.engine, a.variant, a.module)
