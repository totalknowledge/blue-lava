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
    shared_library = "lib/libsulfur-core.so.@SOVERSION@",
)

cc_import(
    name = "sulfur_math_soname_shared",
    shared_library = "lib/libsulfur-math.so.@SOVERSION@",
)

cc_import(
    name = "sulfur_scene_soname_shared",
    shared_library = "lib/libsulfur-scene.so.@SOVERSION@",
)

cc_import(
    name = "sulfur_format_soname_shared",
    shared_library = "lib/libsulfur-format.so.@SOVERSION@",
)

cc_import(
    name = "sulfur_audio_soname_shared",
    shared_library = "lib/libsulfur-audio.so.@SOVERSION@",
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
        ":sulfur_audio_soname_shared",
    ],
)

filegroup(
    name = "sulfur_core_shared_runfiles",
    srcs = glob([
        "lib/libsulfur-core.so*",
        "lib/libsulfur-math.so*",
        "lib/libsulfur-scene.so*",
        "lib/libsulfur-format.so*",
        "lib/libsulfur-audio.so*",
    ]),
)

cc_import(
    name = "sulfur_embed_soname_shared",
    shared_library = "lib/libsulfur-embed.so.@SOVERSION@",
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
    shared_library = "lib/libsulfur-embed-webassembly.so.@SOVERSION@",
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
    shared_library = "lib/libsulfur-embed-javascript.so.@SOVERSION@",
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
    shared_library = "lib/libsulfur-embed-python.so.@SOVERSION@",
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
    shared_library = "lib/libsulfur-embed-java.so.@SOVERSION@",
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

cc_import(
    name = "sulfur_scene_audio_soname_shared",
    shared_library = "lib/libsulfur-scene-audio.so.@SOVERSION@",
)

cc_import(
    name = "sulfur_format_x3d_soname_shared",
    shared_library = "lib/libsulfur-format-x3d.so.@SOVERSION@",
)

cc_library(
    name = "sulfur_format_x3d_shared",
    deps = [
        ":sulfur_modular_shared",
        ":sulfur_embed_soname_shared",
        ":sulfur_scene_audio_soname_shared",
        ":sulfur_format_x3d_soname_shared",
    ],
)

filegroup(
    name = "sulfur_format_x3d_shared_runfiles",
    srcs = glob([
        "lib/libsulfur-format-x3d.so*",
        "lib/libsulfur-scene-audio.so*",
        "lib/libsulfur-embed.so*",
    ]),
)

cc_import(
    name = "sulfur_compute_soname_shared",
    shared_library = "lib/libsulfur-compute.so.@SOVERSION@",
)

cc_import(
    name = "sulfur_graphics_soname_shared",
    shared_library = "lib/libsulfur-graphics.so.@SOVERSION@",
)

cc_import(
    name = "sulfur_window_soname_shared",
    shared_library = "lib/libsulfur-window.so.@SOVERSION@",
)

cc_import(
    name = "sulfur_ui_soname_shared",
    shared_library = "lib/libsulfur-ui.so.@SOVERSION@",
)

cc_library(
    name = "sulfur_compute_shared",
    deps = [
        ":sulfur_modular_shared",
        ":sulfur_compute_soname_shared",
    ],
)

filegroup(
    name = "sulfur_compute_shared_runfiles",
    srcs = glob(["lib/libsulfur-compute.so*"]),
)

cc_library(
    name = "sulfur_graphics_shared",
    deps = [
        ":sulfur_modular_shared",
        ":sulfur_compute_soname_shared",
        ":sulfur_graphics_soname_shared",
    ],
)

filegroup(
    name = "sulfur_graphics_shared_runfiles",
    srcs = glob([
        "lib/libsulfur-compute.so*",
        "lib/libsulfur-graphics.so*",
    ]),
)

cc_library(
    name = "sulfur_window_shared",
    deps = [
        ":sulfur_modular_shared",
        ":sulfur_compute_soname_shared",
        ":sulfur_graphics_soname_shared",
        ":sulfur_window_soname_shared",
    ],
)

cc_library(
    name = "sulfur_ui_shared",
    deps = [
        ":sulfur_window_shared",
        ":sulfur_ui_soname_shared",
    ],
)

filegroup(
    name = "sulfur_client_shared_runfiles",
    srcs = glob([
        "lib/libsulfur-compute.so*",
        "lib/libsulfur-graphics.so*",
        "lib/libsulfur-window.so*",
        "lib/libsulfur-ui.so*",
    ]),
)
EOF

sulfur_soversion=$(find "$staging_root/lib" -maxdepth 1 -name 'libsulfur-core.so.*' -printf '%f\n' |
  sed -n 's/^libsulfur-core\.so\.\([0-9][0-9]*\)$/\1/p' | head -n 1)
if [[ -z "$sulfur_soversion" ]]; then
  echo "Error: Sulfur SDK does not contain a versioned libsulfur-core.so.N library." >&2
  exit 1
fi
sed -i "s/@SOVERSION@/$sulfur_soversion/g" "$staging_root/BUILD.bazel"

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
