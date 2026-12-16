#!/usr/bin/env bash
set -euo pipefail

resolve_image() {
  if [[ -n "${ZMK_DOCKER_IMAGE:-}" ]]; then
    echo "$ZMK_DOCKER_IMAGE"
    return
  fi
  for candidate in \
    "zmkfirmware/zmk-build-arm:stable" \
    "docker-hub.tw.ee/zmkfirmware/zmk-build-arm:stable"; do
    if docker image inspect "$candidate" >/dev/null 2>&1; then
      echo "$candidate"
      return
    fi
  done
  echo "zmkfirmware/zmk-build-arm:stable"
}

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE=""
VOLUME="${ZMK_CACHE_VOLUME:-zmk-config-west-cache}"
BOARD="${ZMK_BOARD:-nice_nano//zmk}"
RELEASE_TAG="${ZMK_RELEASE_TAG:-latest-build}"
MAX_HISTORY="${ZMK_MAX_HISTORY:-15}"
FIRMWARE_DIR="${REPO_ROOT}/firmware"

TARGET="both"
CLEAN=0
UPDATE=0
PUBLISH=0
PUBLISH_ONLY=0
BUILD_NOTE=""

usage() {
  cat <<'EOF'
Usage: scripts/zmk-build.sh [left|right|both|reset] [options]

Targets:
  both    Build sofle_left and sofle_right (default)
  left    Build sofle_left only
  right   Build sofle_right only
  reset   Build settings_reset only

Options:
  -c, --clean         Force pristine rebuild for selected target(s)
  -u, --update        Run `west update` before building
  -p, --publish       Upload firmware/*.uf2 and manifest.json to GitHub Releases
      --publish-only  Upload existing firmware/ artifacts without rebuilding
  -m, --note TEXT     Human-readable build note shown in Emacs and Android app
  -h, --help          Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    both|left|right|reset)
      TARGET="$1"
      shift
      ;;
    -c|--clean)
      CLEAN=1
      shift
      ;;
    -u|--update)
      UPDATE=1
      shift
      ;;
    -p|--publish)
      PUBLISH=1
      shift
      ;;
    --publish-only)
      PUBLISH=1
      PUBLISH_ONLY=1
      shift
      ;;
    -m|--note)
      BUILD_NOTE="${2:-}"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

case "$TARGET" in
  both)  SHIELDS="sofle_left sofle_right" ;;
  left)  SHIELDS="sofle_left" ;;
  right) SHIELDS="sofle_right" ;;
  reset) SHIELDS="settings_reset" ;;
esac

ensure_docker() {
  if ! command -v docker >/dev/null 2>&1; then
    echo "Error: docker CLI not found." >&2
    exit 1
  fi
  if ! docker info >/dev/null 2>&1; then
    if command -v colima >/dev/null 2>&1; then
      echo "==> Starting Colima..."
      colima start
    else
      echo "Error: Docker daemon is not running." >&2
      exit 1
    fi
  fi
}

write_manifest() {
  python3 - "$REPO_ROOT" "$FIRMWARE_DIR" "$BOARD" "$BUILD_NOTE" <<'PY'
import datetime, hashlib, json, os, re, subprocess, sys

repo_root, fw_dir, board, note = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4].strip()

def git(*args):
    try:
        return subprocess.check_output(["git", "-C", repo_root, *args], text=True, stderr=subprocess.DEVNULL).strip()
    except Exception:
        return ""

now = datetime.datetime.now(datetime.timezone.utc)
build_id = "build-" + now.strftime("%Y%m%d-%H%M%S")
sha = git("rev-parse", "--short", "HEAD")
branch = git("rev-parse", "--abbrev-ref", "HEAD")
commit_msg = git("log", "-1", "--pretty=%s")
dirty = bool(git("status", "--porcelain", "--", "config", "build.yaml"))

# Compute semantic key-by-key changes against the previous published keymap (or HEAD).
def parse_keymap(text):
    layers = []
    # Strip block and line comments for clean tokenization
    clean = re.sub(r"/\*.*?\*/", " ", text, flags=re.S)
    clean = re.sub(r"//.*", " ", clean)
    km = re.search(r"\bkeymap\s*\{", clean)
    if not km:
        return layers
    pos = km.end()
    while pos < len(clean):
        m = re.search(r"([A-Za-z0-9_-]+)\s*\{", clean[pos:])
        if not m:
            break
        node_start = pos + m.end()
        depth = 1
        i = node_start
        while i < len(clean) and depth > 0:
            if clean[i] == "{":
                depth += 1
            elif clean[i] == "}":
                depth -= 1
            i += 1
        body = clean[node_start:i - 1]
        pos = i
        bm = re.search(r"\bbindings\s*=\s*<([^>]*)>", body)
        if not bm:
            continue
        dm = re.search(r'display-name\s*=\s*"([^"]*)"', body)
        name = dm.group(1) if dm else m.group(1)
        toks = re.findall(r"&[^\s&<>]+|[^\s<>]+", bm.group(1))
        bindings = []
        cur = []
        for t in toks:
            if t.startswith("&"):
                if cur:
                    bindings.append(" ".join(cur))
                cur = [t]
            elif cur:
                cur.append(t)
        if cur:
            bindings.append(" ".join(cur))
        sensors = []
        sm = re.search(r"\bsensor-bindings\s*=\s*([^;]+);", body)
        if sm:
            for grp in re.findall(r"<([^>]*)>", sm.group(1)):
                st = re.findall(r"&[^\s&<>]+|[^\s<>]+", grp)
                scur = []
                for t in st:
                    if t.startswith("&"):
                        if scur:
                            sensors.append(" ".join(scur))
                        scur = [t]
                    elif scur:
                        scur.append(t)
                if scur:
                    sensors.append(" ".join(scur))
        layers.append((name, bindings, sensors))
    return layers

def pretty_binding(b):
    b = (b or "").strip()
    if b == "&trans":
        return "▽"
    if b == "&none":
        return "none"
    if b.startswith("&kp "):
        return b[4:]
    if b.startswith("&scroll_encoder "):
        return "Scroll " + b[16:].replace("SCRL_", "")
    if b.startswith("&inc_dec_kp "):
        return b[12:]
    return b

def pos_name(idx):
    if idx == 42:
        return "Left Enc Click"
    if idx == 43:
        return "Right Enc Click"
    return f"Key #{idx}"

km_path = os.path.join(repo_root, "config", "sofle.keymap")
conf_path = os.path.join(repo_root, "config", "sofle.conf")
snap_dir = os.path.join(fw_dir, ".last-published")
snap_km = os.path.join(snap_dir, "sofle.keymap")
snap_conf = os.path.join(snap_dir, "sofle.conf")

cur_km_text = open(km_path, encoding="utf-8").read() if os.path.isfile(km_path) else ""
if os.path.isfile(snap_km):
    prev_km_text = open(snap_km, encoding="utf-8").read()
else:
    prev_km_text = git("show", "HEAD:config/sofle.keymap") if dirty else git("show", "HEAD~1:config/sofle.keymap")

cur_layers = parse_keymap(cur_km_text)
prev_layers = parse_keymap(prev_km_text)
layers = [name for name, _, _ in cur_layers]

summary = []
prev_by_name = {n: (b, s) for n, b, s in prev_layers}
for name, bindings, sensors in cur_layers:
    if name not in prev_by_name:
        summary.append(f"{name}: added layer")
        continue
    old_b, old_s = prev_by_name[name]
    for idx, (a, b) in enumerate(zip(old_b, bindings)):
        if a != b:
            summary.append(f"{name} · {pos_name(idx)}: {pretty_binding(a)} → {pretty_binding(b)}")
    for idx in range(max(len(old_s), len(sensors))):
        a = old_s[idx] if idx < len(old_s) else "(none)"
        b = sensors[idx] if idx < len(sensors) else "(none)"
        if a != b:
            enc = "Left Encoder" if idx == 0 else "Right Encoder"
            summary.append(f"{name} · {enc}: {pretty_binding(a)} → {pretty_binding(b)}")

# Check .conf toggles against previous published snapshot (or git HEAD).
cur_conf_lines = set()
if os.path.isfile(conf_path):
    for line in open(conf_path, encoding="utf-8"):
        s = line.strip()
        if s and not s.startswith("#"):
            cur_conf_lines.add(s)

prev_conf_lines = set()
prev_conf_text = ""
if os.path.isfile(snap_conf):
    prev_conf_text = open(snap_conf, encoding="utf-8").read()
else:
    prev_conf_text = git("show", "HEAD:config/sofle.conf") if dirty else git("show", "HEAD~1:config/sofle.conf")
for line in prev_conf_text.splitlines():
    s = line.strip()
    if s and not s.startswith("#"):
        prev_conf_lines.add(s)

for line in sorted(cur_conf_lines - prev_conf_lines):
    summary.append(f"config · +{line}")
for line in sorted(prev_conf_lines - cur_conf_lines):
    summary.append(f"config · -{line}")

summary = summary[:8]

if not note:
    if not dirty and commit_msg:
        note = commit_msg
    elif summary:
        note = "Keymap update"
    else:
        note = "Firmware build"

artifacts = {}
for key, fname in [("left", "sofle_left.uf2"), ("right", "sofle_right.uf2"), ("reset", "settings_reset.uf2")]:
    path = os.path.join(fw_dir, fname)
    if os.path.isfile(path):
        with open(path, "rb") as f:
            data = f.read()
        mtime = datetime.datetime.fromtimestamp(os.path.getmtime(path), tz=datetime.timezone.utc)
        artifacts[key] = {
            "file": fname,
            "sha256": hashlib.sha256(data).hexdigest(),
            "size": len(data),
            "built_at": mtime.strftime("%Y-%m-%dT%H:%M:%SZ"),
        }

manifest = {
    "version": 2,
    "build_id": build_id,
    "note": note,
    "built_at": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
    "board": board,
    "layers": layers,
    "changes": summary,
    "git": {
        "sha": sha,
        "branch": branch,
        "dirty": dirty,
        "message": commit_msg,
    },
    "artifacts": artifacts,
}

out_path = os.path.join(fw_dir, "manifest.json")
with open(out_path, "w", encoding="utf-8") as f:
    json.dump(manifest, f, indent=2)
    f.write("\n")

print(f"==> Wrote {out_path} ({build_id}: {note})")
PY
}

publish_release() {
  if ! command -v gh >/dev/null 2>&1; then
    echo "Error: gh CLI not found." >&2
    exit 1
  fi
  if [[ ! -f "${FIRMWARE_DIR}/manifest.json" ]] || [[ -n "$BUILD_NOTE" ]]; then
    write_manifest
  fi

  local files=()
  for f in "${FIRMWARE_DIR}/manifest.json" \
           "${FIRMWARE_DIR}/sofle_left.uf2" \
           "${FIRMWARE_DIR}/sofle_right.uf2" \
           "${FIRMWARE_DIR}/settings_reset.uf2"; do
    [[ -f "$f" ]] && files+=("$f")
  done
  if [[ ${#files[@]} -eq 0 ]]; then
    echo "Error: no firmware artifacts found in ${FIRMWARE_DIR}" >&2
    exit 1
  fi

  local repo_slug
  repo_slug="$(gh repo view --json nameWithOwner -q .nameWithOwner --repo "$(git -C "$REPO_ROOT" remote get-url origin)" 2>/dev/null || true)"
  if [[ -z "$repo_slug" ]]; then
    repo_slug="$(cd "$REPO_ROOT" && gh repo view --json nameWithOwner -q .nameWithOwner)"
  fi

  local build_id title notes
  build_id="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("build_id","build-latest"))' "${FIRMWARE_DIR}/manifest.json")"
  title="$(python3 -c 'import json,sys; m=json.load(open(sys.argv[1])); print(m.get("note") or m.get("build_id") or "Firmware Build")' "${FIRMWARE_DIR}/manifest.json")"
  notes="$(python3 - "${FIRMWARE_DIR}/manifest.json" <<'PY'
import json, sys
m = json.load(open(sys.argv[1]))
lines = [
    f"**{m.get('note', 'Firmware build')}**",
    f"Build ID: `{m.get('build_id', '')}` · Built at: `{m['built_at']}`",
]
changes = m.get("changes") or []
if changes:
    lines.append("")
    lines.append("Changes:")
    for c in changes:
        lines.append(f"- `{c}`")
lines.append("")
lines.append("Artifacts:")
for k, a in m.get("artifacts", {}).items():
    lines.append(f"- `{a['file']}` ({a['size']} bytes, sha256 `{a['sha256'][:12]}`)")
print("\n".join(lines))
PY
)"

  # 1. Create a versioned history release so older builds remain available for rollback.
  echo "==> Publishing versioned build '${build_id}' to ${repo_slug}..."
  if gh release view "$build_id" --repo "$repo_slug" >/dev/null 2>&1; then
    gh release upload "$build_id" "${files[@]}" --clobber --repo "$repo_slug"
    gh release edit "$build_id" --title "$title" --notes "$notes" --repo "$repo_slug" >/dev/null
  else
    gh release create "$build_id" "${files[@]}" \
      --repo "$repo_slug" \
      --title "$title" \
      --notes "$notes"
  fi

  # 2. Also update rolling `latest-build` tag for compatibility.
  echo "==> Updating rolling release '${RELEASE_TAG}'..."
  if gh release view "$RELEASE_TAG" --repo "$repo_slug" >/dev/null 2>&1; then
    gh release upload "$RELEASE_TAG" "${files[@]}" --clobber --repo "$repo_slug"
    gh release edit "$RELEASE_TAG" --title "$title" --notes "$notes" --repo "$repo_slug" >/dev/null
  else
    gh release create "$RELEASE_TAG" "${files[@]}" \
      --repo "$repo_slug" \
      --title "$title" \
      --notes "$notes"
  fi

  # 3. Prune old build-* releases beyond MAX_HISTORY.
  local old_tags
  old_tags="$(gh release list --repo "$repo_slug" --limit 50 --json tagName -q '[.[] | select(.tagName | startswith("build-")) | .tagName] | .['"${MAX_HISTORY}"':] | .[]' 2>/dev/null || true)"
  if [[ -n "$old_tags" ]]; then
    while IFS= read -r tag; do
      [[ -z "$tag" ]] && continue
      echo "==> Pruning old build release '${tag}'..."
      gh release delete "$tag" --yes --cleanup-tag --repo "$repo_slug" >/dev/null 2>&1 || true
    done <<< "$old_tags"
  fi

  # 4. Save snapshot of published config so the next build diffs against this release.
  mkdir -p "${FIRMWARE_DIR}/.last-published"
  cp "${REPO_ROOT}/config/sofle.keymap" "${FIRMWARE_DIR}/.last-published/sofle.keymap"
  cp "${REPO_ROOT}/config/sofle.conf" "${FIRMWARE_DIR}/.last-published/sofle.conf"

  echo "==> Published ${build_id} (${title}) to https://github.com/${repo_slug}/releases/tag/${build_id}"
}

if [[ "$PUBLISH_ONLY" -eq 0 ]]; then
  ensure_docker
  IMAGE="$(resolve_image)"
  mkdir -p "$FIRMWARE_DIR"
  docker volume inspect "$VOLUME" >/dev/null 2>&1 || docker volume create "$VOLUME" >/dev/null

  echo "==> Building [${SHIELDS}] for ${BOARD} using ${IMAGE}..."
  START_TS="$(date +%s)"

  docker run --rm \
    -v "${VOLUME}:/workspace" \
    -v "${REPO_ROOT}:/zmk-config" \
    -e "BOARD=${BOARD}" \
    -e "SHIELDS=${SHIELDS}" \
    -e "CLEAN=${CLEAN}" \
    -e "UPDATE=${UPDATE}" \
    "$IMAGE" \
    bash -euo pipefail -c '
      mkdir -p /workspace/config /workspace/build /zmk-config/firmware
      cd /workspace

      need_update="$UPDATE"
      if [[ ! -f /workspace/config/west.yml ]] || ! cmp -s /zmk-config/config/west.yml /workspace/config/west.yml; then
        cp /zmk-config/config/west.yml /workspace/config/west.yml
        need_update=1
      fi

      if [[ ! -d /workspace/.west ]]; then
        echo "==> Initializing west workspace (first run)..."
        west init -l /workspace/config
        need_update=1
      fi

      if [[ "$need_update" -eq 1 ]] || [[ ! -d /workspace/zmk ]]; then
        echo "==> Updating west modules..."
        west update --fetch-opt=--filter=tree:0
      fi

      west zephyr-export >/dev/null

      conf_hash="$(sha256sum /zmk-config/config/*.conf 2>/dev/null | sha256sum | awk "{print \$1}")"

      for shield in $SHIELDS; do
        bdir="/workspace/build/${shield}"
        hash_file="${bdir}/.conf.sha256"
        prev_hash="$(cat "$hash_file" 2>/dev/null || true)"

        if [[ "$CLEAN" -eq 1 ]] || [[ ! -f "${bdir}/build.ninja" ]] || [[ "$conf_hash" != "$prev_hash" ]]; then
          echo "==> Configuring & building ${shield} (pristine)..."
          west build -p always -s zmk/app -d "$bdir" -b "$BOARD" -- \
            -DZMK_CONFIG=/zmk-config/config \
            -DSHIELD="$shield" \
            -DZMK_EXTRA_MODULES=/zmk-config
          echo "$conf_hash" > "$hash_file"
        else
          echo "==> Incremental build for ${shield}..."
          west build -s zmk/app -d "$bdir"
        fi

        cp "${bdir}/zephyr/zmk.uf2" "/zmk-config/firmware/${shield}.uf2"
        echo "==> Built /zmk-config/firmware/${shield}.uf2 ($(stat -c%s "${bdir}/zephyr/zmk.uf2") bytes)"
      done
    '

  END_TS="$(date +%s)"
  write_manifest
  echo "==> Done in $((END_TS - START_TS))s"
fi

if [[ "$PUBLISH" -eq 1 ]]; then
  publish_release
fi
