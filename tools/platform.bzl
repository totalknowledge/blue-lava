"""Platform-specific linker options and host shader tools."""

def elf_linkopts(options):
    return select({
        "@platforms//os:windows": [],
        "//conditions:default": options,
    })

def windows_gui_linkopts():
    """Links a windowed executable for the Windows GUI subsystem, so Windows opens no console for it.

    LDC emits the D entry point as the C runtime's `wmain`.
    """
    return select({
        "@platforms//os:windows": ["/SUBSYSTEM:WINDOWS", "/ENTRY:wmainCRTStartup"],
        "//conditions:default": [],
    })
