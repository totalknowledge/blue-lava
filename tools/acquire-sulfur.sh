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
cat > "$staging_root/BUILD.bazel" <<'EOF'
load("@rules_cc//cc:defs.bzl", "cc_import", "cc_library")

package(default_visibility = ["//visibility:public"])

cc_library(
    name = "sulfur_headers",
    hdrs = glob(["include/**/*.h"]),
    includes = ["include"],
)

cc_import(
    name = "sulfur_core_static",
    static_library = "lib/libsulfur-core.a",
)

cc_import(
    name = "sulfur_math_static",
    static_library = "lib/libsulfur-math.a",
)

cc_import(
    name = "sulfur_scene_static",
    static_library = "lib/libsulfur-scene.a",
)

cc_import(
    name = "sulfur_format_static",
    static_library = "lib/libsulfur-format.a",
)

cc_import(
    name = "sulfur_core_soname_shared",
    shared_library = "lib/libsulfur-core.so.0",
)

cc_import(
    name = "sulfur_math_soname_shared",
    shared_library = "lib/libsulfur-math.so.0",
)

cc_import(
    name = "sulfur_scene_soname_shared",
    shared_library = "lib/libsulfur-scene.so.0",
)

cc_import(
    name = "sulfur_format_soname_shared",
    shared_library = "lib/libsulfur-format.so.0",
)

cc_library(
    name = "sulfur_modular_core_shared",
    deps = [
        ":sulfur_headers",
        ":sulfur_core_soname_shared",
    ],
)

cc_library(
    name = "sulfur_modular_shared",
    deps = [
        ":sulfur_headers",
        ":sulfur_core_soname_shared",
        ":sulfur_math_soname_shared",
        ":sulfur_scene_soname_shared",
        ":sulfur_format_soname_shared",
    ],
)

filegroup(
    name = "sulfur_core_shared_runfiles",
    srcs = glob([
        "lib/libsulfur-core.so*",
        "lib/libsulfur-math.so*",
        "lib/libsulfur-scene.so*",
        "lib/libsulfur-format.so*",
    ]),
)

cc_import(
    name = "sulfur_embed_soname_shared",
    shared_library = "lib/libsulfur-embed.so.0",
)

cc_library(
    name = "sulfur_embed_shared",
    deps = [
        ":sulfur_headers",
        ":sulfur_core_soname_shared",
        ":sulfur_embed_soname_shared",
    ],
)

cc_import(
    name = "sulfur_embed_webassembly_soname_shared",
    shared_library = "lib/libsulfur-embed-webassembly.so.0",
)

cc_library(
    name = "sulfur_embed_webassembly_shared",
    deps = [
        ":sulfur_embed_shared",
        ":sulfur_embed_webassembly_soname_shared",
    ],
)

cc_import(
    name = "sulfur_embed_javascript_soname_shared",
    shared_library = "lib/libsulfur-embed-javascript.so.0",
)

cc_library(
    name = "sulfur_embed_javascript_shared",
    deps = [
        ":sulfur_embed_shared",
        ":sulfur_embed_javascript_soname_shared",
    ],
)

cc_import(
    name = "sulfur_embed_python_soname_shared",
    shared_library = "lib/libsulfur-embed-python.so.0",
)

cc_library(
    name = "sulfur_embed_python_shared",
    deps = [
        ":sulfur_embed_shared",
        ":sulfur_embed_python_soname_shared",
    ],
)

cc_import(
    name = "sulfur_embed_java_soname_shared",
    shared_library = "lib/libsulfur-embed-java.so.0",
)

cc_library(
    name = "sulfur_embed_java_shared",
    deps = [
        ":sulfur_embed_shared",
        ":sulfur_embed_java_soname_shared",
    ],
)

filegroup(
    name = "sulfur_embed_shared_runfiles",
    srcs = glob(["lib/libsulfur-embed*.so*"]),
)
EOF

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
