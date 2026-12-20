"""Resolve packaged SDKs or build their native Windows dependencies."""

def _windows_wardrobe(ctx):
    cargo = ctx.which("cargo")
    if not cargo:
        fail("Install Rust with the x86_64-pc-windows-msvc toolchain or stage external/wardrobe.")
    revision = "93c083af910190eae36ce0ed4afa29f6abfac934"
    ctx.download_and_extract(
        url = "https://codeload.github.com/totalknowledge/wardrobe/zip/" + revision,
        type = "zip",
        stripPrefix = "wardrobe-" + revision,
        output = "src",
    )
    target = "x86_64-pc-windows-msvc"
    result = ctx.execute([cargo, "build", "--locked", "--release", "--target", target,
                          "--manifest-path", "src/Cargo.toml", "-p", "wardrobe-c",
                          "--target-dir", "target"], timeout = 900)
    if result.return_code:
        fail("Wardrobe MSVC build failed: " + result.stderr)
    ctx.file("include/wardrobe-client.h", ctx.read("src/bindings/c/include/wardrobe-client.h"), executable = False)
    ctx.file("LICENSE", ctx.read("src/bindings/c/LICENSE"), executable = False)
    for name in ["wardrobe_c.dll", "wardrobe_c.dll.lib", "wardrobe_c.lib"]:
        ctx.symlink("target/" + target + "/release/" + name, "lib/" + name)
    ctx.file("BUILD.bazel", """
load("@rules_cc//cc:defs.bzl", "cc_import", "cc_library")
package(default_visibility = ["//visibility:public"])
cc_import(name = "wardrobe_shared", shared_library = "lib/wardrobe_c.dll", interface_library = "lib/wardrobe_c.dll.lib")
cc_import(name = "wardrobe_static", static_library = "lib/wardrobe_c.lib")
cc_library(name = "wardrobe_headers", hdrs = glob(["include/**/*.h"]), includes = ["include"])
[cc_library(name = "wardrobe_client_" + mode, deps = [":wardrobe_headers", ":wardrobe_" + mode])
 for mode in ["shared", "static"]]
filegroup(name = "wardrobe_shared_runfiles", srcs = ["lib/wardrobe_c.dll"])
filegroup(name = "redistribution_notices", srcs = ["LICENSE"])
""")

def windows_sulfur(ctx):
    """Builds @sulfur_sdk from the Sulfur source module on Windows, where no release SDK is staged."""
    ctx.file("BUILD.bazel", """
package(default_visibility = ["//visibility:public"])
components = ["core","compute","math","physics","scene","video","video_playback","video_vulkan","image","format_image","format_svg","format_model","format_opus","format_audio","format_video","format_scene","format_x3d","graphics","graphics_svg","graphics_video","pane","window","ui","audio","scene_physics","scene_audio","network","network_webtransport","network_webtransport_audio","embed","embed_javascript","embed_python","embed_webassembly","embed_java"]
[alias(name = "sulfur_" + key, actual = "@sulfur//:bluelava_" + key)
 for key in components + ["headers"]]
# Static libraries supply their own transitive runtime data. Windows has no Linux sandbox workers.
[filegroup(name = "sulfur_" + key + "_runfiles", srcs = ["@sulfur//:bluelava_" + key])
 for key in components]
filegroup(name = "sulfur_embed_workers", srcs = [])
alias(name = "redistribution_notices", actual = "@sulfur//:bluelava_licenses")
""")

def _resolve(ctx):
    root = ctx.workspace_root.get_child(ctx.attr.path)
    if root.get_child("BUILD.bazel").exists:
        ctx.symlink(root, ".")
    elif "windows" not in ctx.os.name:
        fail("Missing " + ctx.attr.path + ". Run the SDK acquisition scripts first.")
    elif ctx.attr.path == "external/wardrobe":
        _windows_wardrobe(ctx)
    else:
        windows_sulfur(ctx)

local_repository = repository_rule(
    implementation = _resolve,
    attrs = {"path": attr.string(mandatory = True)},
    local = True,
)
