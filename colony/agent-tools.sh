#!/usr/bin/env bash
# Colony agent tools: give any Linux x86_64 agent container headless Godot and
# Blender plus the colony's inspection and export tools, with no fork build,
# no GitHub Actions and no credentials.
#
#   colony/agent-tools.sh install   # download, verify, install into $COLONY_TOOLS_DIR
#   colony/agent-tools.sh smoke     # prove the toolchain end to end, write a JSON receipt
#   colony/agent-tools.sh env       # print the env file path to source
#
# Everything comes from official, checksum-verified sources:
#   Godot   github.com/godotengine/godot release zip, verified against SHA512-SUMS.txt
#   Blender download.blender.org tarball (verified against its .sha256) when that host
#           is reachable, otherwise the Blender Foundation's `bpy` wheel from PyPI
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

RAW=https://raw.githubusercontent.com
BIN="$COLONY_TOOLS_DIR/bin"
ENV_FILE="$COLONY_TOOLS_DIR/env.sh"

log() { printf '[colony-tools] %s\n' "$*" >&2; }
die() { log "FAIL: $*"; exit 1; }
fetch() { curl --fail --location --silent --show-error --retry 2 --connect-timeout 15 --proto '=https' --proto-redir '=https' "$@"; }
need() { command -v "$1" >/dev/null 2>&1 || die "missing required command: $1"; }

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

write_blender_py_tarball() {
  # blender-py SCRIPT [-- args]: one calling shape for both install routes.
  cat > "$BIN/blender-py" <<WRAP
#!/usr/bin/env bash
script="\$1"; shift
exec "$1" --background --factory-startup --python-exit-code 1 --python "\$script" "\$@"
WRAP
  chmod +x "$BIN/blender-py"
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
  write_blender_py_tarball "$dir/$root/blender"
  echo tarball > "$COLONY_TOOLS_DIR/blender.source"
}

install_blender_bpy() {
  need python3
  local venv="$COLONY_TOOLS_DIR/bpy-venv"
  if ! "$venv/bin/python" -I -c "import bpy, sys; sys.exit(bpy.app.version_string != '$BLENDER_VERSION')" 2>/dev/null; then
    log "installing bpy==$BLENDER_VERSION from PyPI (needs the CPython version bpy $BLENDER_VERSION was built for)"
    python3 -m venv "$venv"
    "$venv/bin/python" -m pip install --quiet --disable-pip-version-check "bpy==$BLENDER_VERSION" \
      || die "pip could not install bpy==$BLENDER_VERSION for $(python3 --version); check the wheel's Python tag on PyPI"
  fi
  cat > "$BIN/blender-py" <<WRAP
#!/usr/bin/env bash
# bpy module route: the script runs in-process with Blender in background mode.
script="\$1"; shift
exec "$venv/bin/python" -I "\$script" "\$@"
WRAP
  chmod +x "$BIN/blender-py"
  [[ -L "$BIN/blender" ]] && unlink "$BIN/blender"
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
}

write_env() {
  cat > "$ENV_FILE" <<ENV
# Source this file: . "$ENV_FILE"
export PATH="$BIN:\$PATH"
export COLONY_TOOLS_DIR="$COLONY_TOOLS_DIR"
export COLONY_GODOT_SCENE_INSPECT="$COLONY_TOOLS_DIR/colony/godot/colony_scene_inspect.gd"
export COLONY_GODOT_RUNTIME_INSPECT="$COLONY_TOOLS_DIR/colony/godot/colony_runtime_inspect.gd"
export COLONY_BLENDER_BATCH_GLB_CLI="$COLONY_TOOLS_DIR/colony/blender/colony_batch_glb/cli.py"
export COLONY_BLENDER_INSPECT_SOURCE="$COLONY_TOOLS_DIR/colony/blender/colony_batch_glb/inspect_source.py"
ENV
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
  log "installed. Next: . \"$ENV_FILE\" && $0 smoke"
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
  local s_godot=fail s_scene=fail s_runtime=fail s_blender=fail s_export=fail s_handoff=fail s_verify=skipped
  godot --headless --version >"$work/godot.version" 2>&1 && s_godot=pass
  godot --headless --path "$proj" --import >"$work/import.log" 2>&1 || true
  godot --headless --path "$proj" --script "$COLONY_GODOT_SCENE_INSPECT" -- res://main.tscn "$out/scene.json" \
    >"$work/scene.log" 2>&1 && s_scene=pass
  godot --headless --fixed-fps 60 --path "$proj" --script "$COLONY_GODOT_RUNTIME_INSPECT" -- res://main.tscn "$out/runtime.json" 3 \
    >"$work/runtime.log" 2>&1 && s_runtime=pass
  blender-py "$work/make_cube.py" -- "$work/blend/cube.blend" >"$work/blender.log" 2>&1 \
    && [[ -f "$work/blend/cube.blend" ]] && s_blender=pass
  blender-py "$COLONY_BLENDER_BATCH_GLB_CLI" -- --input-dir "$work/blend" --output-dir "$out/glb" \
    >"$work/export.log" 2>&1 && s_export=pass
  if [[ -f "$out/glb/cube.glb" ]]; then
    cp "$out/glb/cube.glb" "$proj/assets/"
    godot --headless --path "$proj" --import >"$work/handoff.log" 2>&1 || true
    compgen -G "$proj/.godot/imported/cube.glb-*.scn" >/dev/null && s_handoff=pass
  fi
  if [[ -n "${COLONY_GODOT_FORK_BIN:-}" ]]; then
    if "$COLONY_GODOT_FORK_BIN" --headless --path "$proj" --verify-json "$out/verify.json" >"$work/verify.log" 2>&1; then
      s_verify=pass
    else
      s_verify=fail
    fi
  fi
  local rc=0
  python3 -I - "$receipt" "$work" "$out" "$COLONY_TOOLS_DIR" "${COLONY_SURFACE:-unlabelled}" "${COLONY_NATIVE:-false}" \
    "$s_godot" "$s_scene" "$s_runtime" "$s_blender" "$s_export" "$s_handoff" "$s_verify" <<'PY' || rc=$?
import datetime, json, os, platform, sys
receipt, work, out, tools, surface, native, *states = sys.argv[1:]
names = ["godot_headless", "godot_scene_inspector", "godot_runtime_inspector",
         "blender_background", "blender_batch_glb_export", "blender_to_godot_glb_import",
         "godot_fork_verify_json"]
checks = dict(zip(names, states))
def read(path):
    try:
        with open(path) as fh:
            return fh.read().strip()
    except OSError:
        return None
try:
    with open(os.path.join(out, "glb", "cube.qa.json")) as fh:
        qa = json.load(fh)["counts"]
except Exception:
    qa = None
version_lines = (read(os.path.join(work, "godot.version")) or "").splitlines()
doc = {
    "schema": "colony.agent-tools-smoke/v1",
    "at_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
    "surface": surface,
    "native": native == "true",
    "host": {"system": platform.system(), "machine": platform.machine(), "python": platform.python_version()},
    "godot_version": version_lines[-1] if version_lines else None,
    "blender_source": read(os.path.join(tools, "blender.source")),
    "colony_refs": read(os.path.join(tools, "colony", "refs.txt")),
    "glb_qa_counts": qa,
    "checks": checks,
    "ok": all(v in ("pass", "skipped") for v in checks.values()),
}
with open(receipt, "w") as fh:
    json.dump(doc, fh, indent=2, sort_keys=True)
print(json.dumps(doc, indent=2, sort_keys=True))
sys.exit(0 if doc["ok"] else 1)
PY
  if [[ $rc -ne 0 ]]; then
    log "smoke failed; logs follow"
    tail -n 20 "$work"/*.log >&2 || true
    log "work dir kept for inspection: $work"
  fi
  return "$rc"
}

case "${1:-}" in
  install) cmd_install ;;
  smoke) cmd_smoke ;;
  env) echo "$ENV_FILE" ;;
  *) echo "usage: $0 install|smoke|env" >&2; exit 2 ;;
esac
