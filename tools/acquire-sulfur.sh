#!/usr/bin/env bash
set -euo pipefail

repository_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source_root="${SULFUR_SOURCE_DIR:-$repository_root/../sulfur}"
source_distribution="$source_root/dist"
destination_root="${SULFUR_ARTIFACTS_DIR:-$repository_root/external/sulfur}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --source)
      [[ $# -ge 2 ]] || { echo "Error: --source requires a Sulfur source directory." >&2; exit 2; }
      source_root="$2"
      source_distribution="$source_root/dist"
      shift 2
      ;;
    --destination)
      [[ $# -ge 2 ]] || { echo "Error: --destination requires an output directory." >&2; exit 2; }
      destination_root="$2"
      shift 2
      ;;
    --help|-h)
      cat <<'EOF'
Usage: ./tools/acquire-sulfur.sh [--source /path/to/sulfur] [--destination /path/to/sdk]

Preserve ../sulfur/dist/ in external/sulfur/ and validate its manifest and pkg-config metadata.
EOF
      exit 0
      ;;
    *)
      echo "Error: Unknown argument '$1'." >&2
      exit 2
      ;;
  esac
done

if [[ ! -d "$source_distribution" ]]; then
  echo "Error: Packaged Sulfur SDK not found at '$source_distribution'." >&2
  echo "Run Sulfur's SDK packaging process before acquiring dependencies." >&2
  exit 1
fi

for required_file in manifest.json VERSION include/sulfur/status.h; do
  if [[ ! -e "$source_distribution/$required_file" ]]; then
    echo "Error: Sulfur SDK is missing required artifact '$required_file'." >&2
    exit 1
  fi
done

python3 - "$source_distribution/manifest.json" <<'PY'
import json
import sys

manifest_path = sys.argv[1]
with open(manifest_path, "r", encoding="utf-8") as stream:
    manifest = json.load(stream)

required = ("project", "version", "target_os", "architecture", "public_headers", "artifacts")
missing = [key for key in required if key not in manifest]
if manifest.get("project") != "Sulfur":
    raise SystemExit("Error: distribution manifest is not for Sulfur.")
if missing:
    raise SystemExit("Error: distribution manifest is missing fields: " + ", ".join(missing))
if not manifest["public_headers"]:
    raise SystemExit("Error: distribution manifest contains no public headers.")
if not manifest["artifacts"]:
    raise SystemExit("Error: complete Sulfur SDK artifacts are missing from the distribution manifest.")
PY

if ! command -v pkg-config >/dev/null 2>&1; then
  echo "Error: pkg-config is required to validate and consume the Sulfur SDK." >&2
  exit 127
fi

pkgconfig_dir="$source_distribution/lib/pkgconfig"
if [[ ! -d "$pkgconfig_dir" ]]; then
  echo "Error: Sulfur SDK is missing lib/pkgconfig metadata." >&2
  exit 1
fi

pc_count=$(find "$pkgconfig_dir" -maxdepth 1 -type f -name '*.pc' | wc -l)
if [[ "$pc_count" -eq 0 ]]; then
  echo "Error: Sulfur SDK contains no pkg-config metadata in lib/pkgconfig/." >&2
  exit 1
fi

mkdir -p "$destination_root"
destination_parent=$(cd "$(dirname "$destination_root")" && pwd)
destination_name=$(basename "$destination_root")
staging_root=$(mktemp -d "$destination_parent/.sulfur-acquire.XXXXXX")
trap 'rm -rf "$staging_root"' EXIT

cp -a "$source_distribution/." "$staging_root/"
printf 'repo(default_package_metadata = [])\n' > "$staging_root/REPO.bazel"
cat > "$staging_root/MODULE.bazel" <<'EOF'
module(
    name = "sulfur_sdk",
    version = "0.0.0",
)
EOF
# One Bazel target per Sulfur SDK library, generated from the distribution manifest so the targets
# follow Sulfur's modular library structure. @sulfur_sdk//:sulfur_<subsystem> links that library and
# every library it requires; @sulfur_sdk//:sulfur_<subsystem>_runfiles carries their shared objects.
# Adapters that Sulfur discovers at run time, such as the X3D scene adapter and the Embed language
# adapters, need no link: consumers add their runfiles where they want them available.
python3 - "$staging_root/manifest.json" "$staging_root/BUILD.bazel" <<'PY'
import json
import sys

manifest_path, build_path = sys.argv[1], sys.argv[2]
with open(manifest_path, "r", encoding="utf-8") as stream:
    manifest = json.load(stream)

libraries = [entry for entry in manifest.get("libraries", []) if entry.get("model") == "modular"]
if not any(entry["subsystem"] == "core" for entry in libraries):
    raise SystemExit("Error: the distribution manifest lists no modular sulfur-core library.")


def target(subsystem):
    return "sulfur_" + subsystem.replace("-", "_")


lines = [
    'load("@rules_cc//cc:defs.bzl", "cc_import", "cc_library")',
    "",
    'package(default_visibility = ["//visibility:public"])',
    "",
    "cc_library(",
    '    name = "sulfur_headers",',
    '    hdrs = glob(["include/**/*.h"]),',
    '    includes = ["include"],',
    ")",
    "",
    "filegroup(",
    '    name = "sulfur_embed_workers",',
    '    srcs = glob(["libexec/sulfur-embed-*-worker"]),',
    ")",
    "",
    "filegroup(",
    '    name = "redistribution_notices",',
    '    srcs = glob(["redistribution-notices.json", "share/sulfur/licenses/**"]),',
    ")",
]
requirements = {entry["subsystem"]: list(entry.get("requires", [])) for entry in libraries}
def required_closure(subsystem):
    closure, pending = [], [subsystem]
    while pending:
        current = pending.pop(0)
        if current not in closure:
            closure.append(current)
            pending += requirements.get(current, [])
    return closure
for entry in libraries:
    name = target(entry["subsystem"])
    closure = required_closure(entry["subsystem"])
    lines += ["", "cc_import(", '    name = "%s_library",' % name,
              '    shared_library = "lib/%s",' % entry["soname"], ")"]
    lines += ["", "cc_library(", '    name = "%s",' % name, "    deps = [", '        ":sulfur_headers",']
    lines += ['        ":%s_library",' % target(subsystem) for subsystem in closure]
    lines += ["    ],", ")"]
    lines += ["", "filegroup(", '    name = "%s_runfiles",' % name, "    srcs = glob(["]
    lines += ['        "lib/libsulfur-%s.so*",' % subsystem for subsystem in closure]
    lines += ["    ]),", ")"]
with open(build_path, "w", encoding="utf-8") as stream:
    stream.write("\n".join(lines) + "\n")
PY

PKG_CONFIG_PATH="$staging_root/lib/pkgconfig" pkg-config --exists sulfur-core 2>/dev/null || true

for pc_file in "$staging_root/lib/pkgconfig"/*.pc; do
  package_name=$(basename "$pc_file" .pc)
  PKG_CONFIG_PATH="$staging_root/lib/pkgconfig" pkg-config --validate "$package_name" >/dev/null
done

old_destination=""
if [[ -d "$destination_root" ]]; then
  old_destination=$(mktemp -d "$destination_parent/.sulfur-old.XXXXXX")
  mv "$destination_root" "$old_destination/$destination_name"
fi

if mv "$staging_root" "$destination_root"; then
  staging_root=""
else
  if [[ -n "$old_destination" ]]; then mv "$old_destination/$destination_name" "$destination_root"; fi
  exit 1
fi

if [[ -n "$old_destination" ]]; then rm -rf "$old_destination"; fi
trap - EXIT

echo "Acquired complete Sulfur SDK at $destination_root"
