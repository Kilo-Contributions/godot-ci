#!/usr/bin/env bash
# Colony agent tools: give any Linux x86_64 agent container headless Godot and
# Blender plus the colony's inspection and export tools, with no fork build,
# no GitHub Actions and no credentials.
#
#   colony/agent-tools.sh install   # download, verify, install into $COLONY_TOOLS_DIR
#   colony/agent-tools.sh smoke     # prove the toolchain end to end, write a JSON receipt
#   colony/agent-tools.sh env       # print the env file path to source (after install)
#
# Sources and integrity:
#   Godot   github.com/godotengine/godot release zip, verified against SHA512-SUMS.txt
#   Blender download.blender.org tarball, verified against its .sha256, when that host
#           is reachable; otherwise the Blender Foundation `bpy` wheel from PyPI,
#           verified against a pinned SHA-256 (its dependencies are index-trusted)
#   Colony  inspector/addon files from the Kilo-Contributions forks at pinned commit SHAs
#
# The colony's Blender fork changes are pure Python and its Godot inspectors are
# GDScript, so stock binaries run them. Only Godot's `--verify-json` flag needs the
# compiled fork; point COLONY_GODOT_FORK_BIN at such a binary to include it.
set -euo pipefail

GODOT_VERSION="${GODOT_VERSION:-4.7.1}"
GODOT_RELEASE="${GODOT_RELEASE:-stable}"
BLENDER_VERSION="${BLENDER_VERSION:-5.3.0}"
COLONY_TOOLS_DIR="${COLONY_TOOLS_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/colony-tools}"
# Pinned colony tool sources. Override to test another commit.
COLONY_GODOT_SCRIPTS_REF="${COLONY_GODOT_SCRIPTS_REF:-3d1bd974a2493f87c7d7746d5c54d7b68462b6dd}"
COLONY_BLENDER_ADDON_REF="${COLONY_BLENDER_ADDON_REF:-23d97ba77372eadc5434016cac794652be3eee92}"
# blender = official tarball only, bpy = PyPI wheel only, auto = tarball then wheel.
COLONY_BLENDER_SOURCE="${COLONY_BLENDER_SOURCE:-auto}"
# SHA-256 of bpy-5.3.0-cp313-cp313-manylinux_2_28_x86_64.whl (matches PyPI's published digest).
# Set COLONY_BPY_SHA256 when using another BLENDER_VERSION with the bpy route.
if [[ -z "${COLONY_BPY_SHA256:-}" && "$BLENDER_VERSION" == 5.3.0 ]]; then
  COLONY_BPY_SHA256=5850cd39369e4cd8c67ed067d39ec1e57426103ddc709436e13209b56665c6a0
fi

RAW=https://raw.githubusercontent.com
BIN="$COLONY_TOOLS_DIR/bin"
ENV_FILE="$COLONY_TOOLS_DIR/env.sh"

log() { printf '[colony-tools] %s\n' "$*" >&2; }
die() { log "FAIL: $*"; exit 1; }
fetch() { curl --fail --location --silent --show-error --retry 2 --connect-timeout 15 --proto '=https' --proto-redir '=https' "$@"; }
need() { command -v "$1" >/dev/null 2>&1 || die "missing required command: $1"; }

# write_wrapper FILE ARGV...: a script that execs ARGV (each word shell-quoted) plus "$@".
write_wrapper() {
  local file="$1"; shift
  { printf '#!/usr/bin/env bash\nscript="$1"; shift\nexec'
    printf ' %q' "$@"
    printf ' "$script" "$@"\n'
  } > "$file"
  chmod +x "$file"
}

install_godot() {
  local tag="${GODOT_VERSION}-${GODOT_RELEASE}"
  local dir="$COLONY_TOOLS_DIR/godot/$tag"
  local zip="Godot_v${tag}_linux.x86_64.zip" exe="Godot_v${tag}_linux.x86_64"
  if [[ -x "$dir/$exe" ]]; then
    log "godot $tag already installed"
  else
    mkdir -p "$dir"
    local base="https://github.com/godotengine/godot/releases/download/$tag"
    log "downloading godot $tag"
    fetch -o "$dir/SHA512-SUMS.txt" "$base/SHA512-SUMS.txt"
    fetch -o "$dir/$zip" "$base/$zip"
    (cd "$dir" && grep -E "  $zip\$" SHA512-SUMS.txt | sha512sum -c --status -) || die "godot checksum mismatch"
    (cd "$dir" && unzip -oq "$zip" && rm -f -- "${zip:?}")
    chmod +x "$dir/$exe"
  fi
  ln -sfn "$dir/$exe" "$BIN/godot"
}

install_blender_tarball() {
  local series="${BLENDER_VERSION%.*}" dir="$COLONY_TOOLS_DIR/blender"
  local file="blender-${BLENDER_VERSION}-linux-x64.tar.xz" root="blender-${BLENDER_VERSION}-linux-x64"
  local base="https://download.blender.org/release/Blender${series}"
  if [[ ! -x "$dir/$root/blender" ]]; then
    mkdir -p "$dir"
    fetch --max-time 30 -o "$dir/publisher.sha256" "$base/blender-${BLENDER_VERSION}.sha256" 2>/dev/null || return 1
    log "downloading blender $BLENDER_VERSION tarball"
    fetch -o "$dir/$file" "$base/$file" || return 1
    (cd "$dir" && awk -v f="$file" '$2==f || $2=="*"f {print $1"  "f}' publisher.sha256 | sha256sum -c --status -) \
      || die "blender checksum mismatch"
    tar -xJf "$dir/$file" -C "$dir"
    (cd "$dir" && rm -f -- "${file:?}")
    [[ -x "$dir/$root/blender" ]] || die "blender tarball has no executable $root/blender"
  fi
  ln -sfn "$dir/$root/blender" "$BIN/blender"
  # blender-py SCRIPT [-- args]: one calling shape for both install routes.
  write_wrapper "$BIN/blender-py" "$dir/$root/blender" --background --factory-startup --python-exit-code 1 --python
  echo tarball > "$COLONY_TOOLS_DIR/blender.source"
}

install_blender_bpy() {
  need python3
  [[ -n "${COLONY_BPY_SHA256:-}" ]] || die "no pinned wheel hash for bpy==$BLENDER_VERSION; set COLONY_BPY_SHA256"
  local venv="$COLONY_TOOLS_DIR/bpy-venv" wheels="$COLONY_TOOLS_DIR/bpy-wheel"
  if ! "$venv/bin/python" -I -c "import bpy, sys; sys.exit(bpy.app.version_string != '$BLENDER_VERSION')" 2>/dev/null; then
    log "installing bpy==$BLENDER_VERSION from PyPI (needs the CPython version bpy $BLENDER_VERSION was built for)"
    python3 -m venv "$venv"
    mkdir -p "$wheels"
    "$venv/bin/python" -m pip download --quiet --disable-pip-version-check --no-deps --only-binary=:all: \
      "bpy==$BLENDER_VERSION" -d "$wheels" \
      || die "pip could not fetch a bpy==$BLENDER_VERSION wheel for $(python3 --version); check the wheel's Python tag on PyPI"
    local whl
    whl="$(find "$wheels" -maxdepth 1 -name "bpy-${BLENDER_VERSION}-*.whl" | head -n1)"
    [[ -n "$whl" ]] || die "bpy wheel missing after download"
    [[ "$(sha256sum "$whl" | cut -d ' ' -f1)" == "$COLONY_BPY_SHA256" ]] || die "bpy wheel SHA-256 mismatch: $whl"
    "$venv/bin/python" -m pip install --quiet --disable-pip-version-check "$whl" || die "bpy wheel install failed"
  fi
  # bpy module route: the script runs in-process with Blender in background mode.
  write_wrapper "$BIN/blender-py" "$venv/bin/python" -I
  if [[ -L "$BIN/blender" ]]; then unlink "$BIN/blender"; fi
  echo bpy > "$COLONY_TOOLS_DIR/blender.source"
}

install_colony_files() {
  local g="$COLONY_TOOLS_DIR/colony/godot" b="$COLONY_TOOLS_DIR/colony/blender/colony_batch_glb" f
  mkdir -p "$g" "$b"
  for f in colony_scene_inspect.gd colony_scene_inspect.md colony_runtime_inspect.gd colony_runtime_inspect.md; do
    fetch -o "$g/$f" "$RAW/Kilo-Contributions/godot/$COLONY_GODOT_SCRIPTS_REF/misc/scripts/$f"
  done
  for f in __init__.py cli.py inspect_source.py asset_accept.py godot_handoff_probe.gd README.md SOURCE_INSPECTION.md; do
    fetch -o "$b/$f" "$RAW/Kilo-Contributions/blender/$COLONY_BLENDER_ADDON_REF/scripts/addons_core/colony_batch_glb/$f"
  done
  printf 'godot_scripts_ref=%s\nblender_addon_ref=%s\n' "$COLONY_GODOT_SCRIPTS_REF" "$COLONY_BLENDER_ADDON_REF" \
    > "$COLONY_TOOLS_DIR/colony/refs.txt"
  printf '%s\n' "${GODOT_VERSION}.${GODOT_RELEASE}" > "$COLONY_TOOLS_DIR/godot.expected"
}

write_env() {
  local c="$COLONY_TOOLS_DIR/colony"
  {
    echo '# Source this file to put the colony agent tools on PATH.'
    printf 'export PATH=%q:"$PATH"\n' "$BIN"
    printf 'export COLONY_TOOLS_DIR=%q\n' "$COLONY_TOOLS_DIR"
    printf 'export COLONY_GODOT_SCENE_INSPECT=%q\n' "$c/godot/colony_scene_inspect.gd"
    printf 'export COLONY_GODOT_RUNTIME_INSPECT=%q\n' "$c/godot/colony_runtime_inspect.gd"
    printf 'export COLONY_BLENDER_BATCH_GLB_CLI=%q\n' "$c/blender/colony_batch_glb/cli.py"
    printf 'export COLONY_BLENDER_INSPECT_SOURCE=%q\n' "$c/blender/colony_batch_glb/inspect_source.py"
  } > "$ENV_FILE"
}

cmd_install() {
  need curl; need unzip; need sha512sum; need sha256sum
  [[ "$(uname -s)/$(uname -m)" == Linux/x86_64 ]] || die "only Linux x86_64 is supported (got $(uname -s)/$(uname -m))"
  mkdir -p "$BIN"
  install_godot
  case "$COLONY_BLENDER_SOURCE" in
    blender) install_blender_tarball || die "official Blender tarball unreachable" ;;
    bpy) install_blender_bpy ;;
    auto) install_blender_tarball || { log "download.blender.org unreachable here; using the bpy wheel"; install_blender_bpy; } ;;
    *) die "COLONY_BLENDER_SOURCE must be auto, blender or bpy" ;;
  esac
  install_colony_files
  write_env
  log "installed. Next: . \"\$($0 env)\" && $0 smoke"
}

cmd_smoke() {
  [[ -f "$ENV_FILE" ]] || die "not installed; run: $0 install"
  # shellcheck disable=SC1090
  . "$ENV_FILE"
  need python3
  local work
  work="$(mktemp -d "${TMPDIR:-/tmp}/colony-smoke.XXXXXX")"
  local proj="$work/project" out="$work/out" receipt="${COLONY_SMOKE_RECEIPT:-$PWD/colony-agent-tools-smoke.json}"
  mkdir -p "$proj/assets" "$work/blend" "$out"
  printf 'config_version=5\n[application]\nconfig/name="Colony Agent Tools Smoke"\nrun/main_scene="res://main.tscn"\n' > "$proj/project.godot"
  cat > "$proj/main.tscn" <<'TSCN'
[gd_scene format=3]

[sub_resource type="BoxShape3D" id="box"]

[node name="Main" type="Node3D"]

[node name="Cam" type="Camera3D" parent="."]

[node name="Body" type="StaticBody3D" parent="."]

[node name="Shape" type="CollisionShape3D" parent="Body"]
shape = SubResource("box")
TSCN
  cat > "$work/make_cube.py" <<'PY'
import sys, bpy
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.mesh.primitive_cube_add()
bpy.ops.wm.save_as_mainfile(filepath=sys.argv[sys.argv.index("--") + 1])
PY
  # Exit statuses only; the receipt step below also validates every artefact.
  local x_godot=1 x_scene=1 x_runtime=1 x_blender=1 x_export=1 x_handoff=1 x_verify=skip
  godot --headless --version >"$work/godot.version" 2>&1 && x_godot=0
  godot --headless --path "$proj" --import >"$work/import.log" 2>&1 || true
  godot --headless --path "$proj" --script "$COLONY_GODOT_SCENE_INSPECT" -- res://main.tscn "$out/scene.json" \
    >"$work/scene.log" 2>&1 && x_scene=0
  godot --headless --fixed-fps 60 --path "$proj" --script "$COLONY_GODOT_RUNTIME_INSPECT" -- res://main.tscn "$out/runtime.json" 3 \
    >"$work/runtime.log" 2>&1 && x_runtime=0
  blender-py "$work/make_cube.py" -- "$work/blend/cube.blend" >"$work/blender.log" 2>&1 && x_blender=0
  blender-py "$COLONY_BLENDER_BATCH_GLB_CLI" -- --input-dir "$work/blend" --output-dir "$out/glb" \
    >"$work/export.log" 2>&1 && x_export=0
  if [[ -f "$out/glb/cube.glb" ]]; then
    cp "$out/glb/cube.glb" "$proj/assets/"
    godot --headless --path "$proj" --import >"$work/handoff.log" 2>&1 && x_handoff=0
  fi
  if [[ -n "${COLONY_GODOT_FORK_BIN:-}" ]]; then
    x_verify=1
    "$COLONY_GODOT_FORK_BIN" --headless --path "$proj" --verify-json "$out/verify.json" >"$work/verify.log" 2>&1 && x_verify=0
  fi
  local rc=0
  python3 -I - "$receipt" "$work" "$out" "$proj" "$COLONY_TOOLS_DIR" "${COLONY_SURFACE:-unlabelled}" "${COLONY_NATIVE:-false}" \
    "$x_godot" "$x_scene" "$x_runtime" "$x_blender" "$x_export" "$x_handoff" "$x_verify" <<'PY' || rc=$?
import datetime, glob, json, os, platform, sys
receipt, work, out, proj, tools, surface, native, *codes = sys.argv[1:]
names = ["godot_headless", "godot_scene_inspector", "godot_runtime_inspector",
         "blender_background", "blender_batch_glb_export", "blender_to_godot_glb_import",
         "godot_fork_verify_json"]
exits = dict(zip(names, codes))
problems = {n: [] for n in names}

def read(path):
    try:
        with open(path) as fh:
            return fh.read().strip()
    except OSError:
        return None

def load(name, path):
    try:
        with open(path) as fh:
            return json.load(fh)
    except Exception as exc:
        problems[name].append("unreadable %s: %s" % (os.path.basename(path), exc.__class__.__name__))
        return None

def expect(name, cond, why):
    if not cond:
        problems[name].append(why)

expected = read(os.path.join(tools, "godot.expected")) or ""
want_types = {"Node3D": 1, "Camera3D": 1, "StaticBody3D": 1, "CollisionShape3D": 1}

version_lines = (read(os.path.join(work, "godot.version")) or "").splitlines()
godot_version = version_lines[-1] if version_lines else None
expect("godot_headless", bool(godot_version) and godot_version.startswith(expected + "."),
       "version %r does not match pinned %r" % (godot_version, expected))
pinned_engine = expected.replace(".stable", "-stable")

scene = load("godot_scene_inspector", os.path.join(out, "scene.json"))
if scene is not None:
    expect("godot_scene_inspector", scene.get("schema") == "colony.godot.scene-inspection.v1", "unexpected schema")
    expect("godot_scene_inspector", scene.get("node_count") == 4, "node_count %r != 4" % scene.get("node_count"))
    expect("godot_scene_inspector", scene.get("node_types") == want_types, "node_types differ from fixture")
    expect("godot_scene_inspector", scene.get("truncated") is False, "report truncated")
    expect("godot_scene_inspector", scene.get("source_unchanged") is True, "scene source changed")
    expect("godot_scene_inspector", str(scene.get("engine", {}).get("string", "")).startswith(pinned_engine),
           "engine identity differs from pinned version")

runtime = load("godot_runtime_inspector", os.path.join(out, "runtime.json"))
if runtime is not None:
    types = runtime.get("node_types") or {}
    expect("godot_runtime_inspector", all(types.get(k, 0) >= v for k, v in want_types.items()),
           "live node census misses fixture types")
    expect("godot_runtime_inspector", runtime.get("truncated") is False, "report truncated")
    expect("godot_runtime_inspector", isinstance(runtime.get("capability_summary"), dict), "no capability_summary")
    expect("godot_runtime_inspector", str(runtime.get("engine", {}).get("string", "")).startswith(pinned_engine),
           "engine identity differs from pinned version")

expect("blender_background", os.path.isfile(os.path.join(work, "blend", "cube.blend")), "cube.blend not written")

qa = load("blender_batch_glb_export", os.path.join(out, "glb", "cube.qa.json"))
counts = qa.get("counts") if isinstance(qa, dict) else None
expect("blender_batch_glb_export", os.path.isfile(os.path.join(out, "glb", "cube.glb")), "cube.glb not written")
expect("blender_batch_glb_export", isinstance(counts, dict) and counts.get("triangles") == 12
       and counts.get("mesh_objects") == 1, "QA counts %r do not describe one 12-triangle cube" % (counts,))
batch = load("blender_batch_glb_export", os.path.join(out, "glb", "batch_receipt.json"))
if batch is not None:
    den = batch.get("denominator", {})
    expect("blender_batch_glb_export", den.get("found") == 1 and den.get("failed") == 0, "batch receipt denominator off")

expect("blender_to_godot_glb_import", bool(glob.glob(os.path.join(proj, ".godot", "imported", "cube.glb-*.scn"))),
       "Godot produced no imported scene for cube.glb")

checks = {}
for n in names:
    if exits[n] == "skip":
        checks[n] = "skipped"
        continue
    if n == "godot_fork_verify_json":
        load(n, os.path.join(out, "verify.json"))
    if exits[n] != "0":
        problems[n].insert(0, "exit %s" % exits[n])
    checks[n] = "fail" if problems[n] else "pass"

toolchain_ok = all(v in ("pass", "skipped") for v in checks.values())
doc = {
    "schema": "colony.agent-tools-smoke/v3",
    "at_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
    # Caller-declared labels from COLONY_SURFACE / COLONY_NATIVE. Not attested:
    # never let these alone satisfy a native acceptance gate.
    "surface_declared": surface,
    "native_declared": native == "true",
    "attested_identity": None,
    "host": {"system": platform.system(), "machine": platform.machine(), "python": platform.python_version()},
    "godot_version": godot_version,
    "godot_expected": expected,
    "blender_source": read(os.path.join(tools, "blender.source")),
    "colony_refs": read(os.path.join(tools, "colony", "refs.txt")),
    "glb_qa_counts": counts,
    "checks": checks,
    "problems": {n: p for n, p in problems.items() if p and checks[n] == "fail"},
    # Stock Godot/Blender toolchain plus colony scripts work end to end.
    "toolchain_ok": toolchain_ok,
    # True only when the fork's --verify-json check also ran and passed.
    "full_colony_qualified": toolchain_ok and checks["godot_fork_verify_json"] == "pass",
}
with open(receipt, "w") as fh:
    json.dump(doc, fh, indent=2, sort_keys=True)
print(json.dumps(doc, indent=2, sort_keys=True))
sys.exit(0 if doc["toolchain_ok"] else 1)
PY
  if [[ $rc -ne 0 ]]; then
    log "smoke failed; logs follow"
    tail -n 20 "$work"/*.log >&2 || true
    log "work dir kept for inspection: $work"
  else
    (cd "${TMPDIR:-/tmp}" && rm -rf -- "${work:?}")
  fi
  return "$rc"
}

case "${1:-}" in
  install) cmd_install ;;
  smoke) cmd_smoke ;;
  env) [[ -f "$ENV_FILE" ]] || die "not installed; run: $0 install"; echo "$ENV_FILE" ;;
  *) echo "usage: $0 install|smoke|env" >&2; exit 2 ;;
esac
