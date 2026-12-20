"""Platform-specific linker options and host shader tools."""

def elf_linkopts(options):
    return select({
        "@platforms//os:windows": [],
        "//conditions:default": options,
    })
