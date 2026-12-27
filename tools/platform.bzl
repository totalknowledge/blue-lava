"""Platform-specific linker options and host shader tools."""

def elf_linkopts(options):
    return select({
        "@platforms//os:windows": [],
        "//conditions:default": options,
    })

def windows_gui_linkopts():
    """Links a windowed executable for the Windows GUI subsystem, so Windows opens no console for it.

    The Windows DMD toolchain emits main, so use the matching CRT startup routine.
    The 8 MB stack is for Intel's Vulkan driver, which can overflow the default 1 MB while it
    compiles Sulfur's shaders.
    """
    return select({
        "@platforms//os:windows": ["/SUBSYSTEM:WINDOWS", "/ENTRY:mainCRTStartup", "/STACK:8388608"],
        "//conditions:default": [],
    })
