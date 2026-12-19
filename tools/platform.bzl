"""Platform-specific linker options and host shader tools."""

def elf_linkopts(options):
    return select({
        "@platforms//os:windows": [],
        "//conditions:default": options,
    })

def _windows_shader_tools(ctx):
    sdk = ctx.getenv("VULKAN_SDK")
    if not sdk:
        fail("Set VULKAN_SDK to the Windows Vulkan SDK installation directory.")
    binaries = ctx.path(sdk).get_child("Bin")
    for name in ["glslc.exe", "spirv-val.exe"]:
        if not binaries.get_child(name).exists:
            fail("Missing Vulkan SDK tool: " + str(binaries.get_child(name)))
    ctx.symlink(binaries, "bin")
    ctx.file("BUILD.bazel", 'exports_files(["bin/glslc.exe", "bin/spirv-val.exe"])\n')

windows_shader_tools = repository_rule(
    implementation = _windows_shader_tools,
    configure = True,
)
