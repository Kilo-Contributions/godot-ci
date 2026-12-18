# Colony agent tools: Godot and Blender in any agent container

One script gives an agent's own Linux x86_64 container headless Godot, headless
Blender and the colony's own tools from the Kilo-Contributions forks. It needs no
fork build, no GitHub Actions run, no artifact download and no credentials.

```sh
colony/agent-tools.sh install          # ~1-3 min; cached under ~/.cache/colony-tools
. "$(colony/agent-tools.sh env)"       # puts godot and blender-py on PATH
COLONY_SURFACE=cloud-container colony/agent-tools.sh smoke   # writes colony-agent-tools-smoke.json
```

## Why stock binaries are enough

- **Blender fork** (`colony/5.3.0/*`): every colony change is the pure-Python addon
  `scripts/addons_core/colony_batch_glb`. Its own README says any Blender 5.3.x runs it.
- **Godot fork** (`colony/4.7.1/*`): the saved-scene and live-runtime inspectors are
  GDScript run with `--script`, so official 4.7.1 runs them. Only `--verify-json`
  lives in `main.cpp` and needs the compiled fork. Set `COLONY_GODOT_FORK_BIN` to a
  fork binary and the smoke test checks it too; otherwise that check reads `skipped`.

## Where each piece comes from

| Piece | Source | Check |
|---|---|---|
| Godot 4.7.1 | `github.com/godotengine/godot` release zip | SHA512-SUMS.txt |
| Blender 5.3.0 | `download.blender.org` tarball when reachable | publisher .sha256 |
| Blender 5.3.0 (fallback) | Blender Foundation `bpy` wheel on PyPI | pinned wheel SHA-256 (`COLONY_BPY_SHA256`); its dependencies are index-trusted |
| Colony scripts | `raw.githubusercontent.com` at pinned commit SHAs | commit-pinned URL |

Some sandboxes block `download.blender.org`; `auto` mode then uses the `bpy` wheel.
`bpy==5.3.0` needs CPython 3.13 and the usual X11/GL client libraries that its
manylinux wheel links against. Force a route with `COLONY_BLENDER_SOURCE=blender|bpy`.

## How agents call the tools

Both Blender routes share one calling shape, `blender-py SCRIPT -- args`:

```sh
# Batch export .blend -> .glb with a QA JSON beside each file
blender-py "$COLONY_BLENDER_BATCH_GLB_CLI" -- --input-dir art/ --output-dir out/

# Saved-scene structure (does not run gameplay; trusted projects only)
godot --headless --path PROJECT --script "$COLONY_GODOT_SCENE_INSPECT" -- res://main.tscn /abs/scene.json

# Live runtime census after N frames (runs project code; trusted projects only)
godot --headless --fixed-fps 60 --path PROJECT --script "$COLONY_GODOT_RUNTIME_INSPECT" -- res://main.tscn /abs/runtime.json 3
```

The inspectors' own docs are installed beside them in `$COLONY_TOOLS_DIR/colony/`.

## Smoke receipt

`smoke` builds a throwaway project, runs both inspectors, makes a cube in Blender,
exports it through the colony addon and imports the GLB into Godot. A check passes
only when its tool exits 0 **and** its artefact validates: the Godot version matches
the pin, both inspector reports parse with the fixture's exact node census and the
pinned engine identity, the GLB's QA JSON reports one 12-triangle cube, the batch
receipt shows 1 found / 0 failed, and Godot writes an imported scene for the GLB.

The receipt is `colony.agent-tools-smoke/v3` JSON with each check, the reasons for
any failure, the pinned refs and the Blender route used. `toolchain_ok` is true when
every check passes or is skipped, and the exit code follows it.
`full_colony_qualified` is true only when the fork's `--verify-json` check also ran
and passed, so a stock-binary run never reads as a qualified colony fork.

`surface_declared` and `native_declared` come from `COLONY_SURFACE` and
`COLONY_NATIVE` (default `unlabelled` and `false`). They are whatever the caller
says, not attested, so no gate should accept them alone as native proof;
`attested_identity` is reserved for a trusted runner to fill in. The work dir is
removed on success and kept on failure. A cloud run is not a native fleet receipt.

## Updating the pins

`COLONY_GODOT_SCRIPTS_REF` and `COLONY_BLENDER_ADDON_REF` choose the fork commits.
Override them per run to try a newer branch head, and update the defaults once that
head has landed on the fork's colony base branch.
