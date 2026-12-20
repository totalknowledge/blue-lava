"""Stage third-party Windows DLLs next to package executables.

Windows loads DLLs from the directory that contains the executable. Bazel
does not copy `cc_import` shared libraries beside `d_binary` / `d_test`
outputs, so a direct launch of `bazel-bin/.../*.exe` fails unless those DLLs
are staged into the same package output directory.

Collect DLLs from dependency runfiles rather than `LibraryToLink.dynamic_library`.
Reading that field makes Bazel emit a shared library for every transitive
`cc_library`, which is not how these Sulfur targets are linked.

One target per package owns the DLL outputs. Several executables in the same
package can then share them through `data`.
"""

def _remember_dll(by_name, src):
    if not src.basename.lower().endswith(".dll"):
        return
    previous = by_name.get(src.basename)
    if previous and previous.path != src.path:
        fail("duplicate runtime DLL %s from %s and %s" % (src.basename, previous.path, src.path))
    by_name[src.basename] = src

def _runfiles_files(runfiles):
    if runfiles == None:
        return []
    return runfiles.files.to_list()

def _windows_runtime_dlls_impl(ctx):
    if not ctx.target_platform_has_constraint(ctx.attr._windows[platform_common.ConstraintValueInfo]):
        return [DefaultInfo(files = depset(), runfiles = ctx.runfiles())]

    by_name = {}
    for src in ctx.files.data:
        _remember_dll(by_name, src)
    for dep in ctx.attr.deps:
        info = dep[DefaultInfo]
        for src in info.files.to_list() + _runfiles_files(info.default_runfiles) + _runfiles_files(info.data_runfiles):
            _remember_dll(by_name, src)

    outputs = []
    for name in sorted(by_name.keys()):
        src = by_name[name]
        out = ctx.actions.declare_file(name)
        ctx.actions.symlink(
            output = out,
            target_file = src,
            is_executable = False,
        )
        outputs.append(out)

    return [DefaultInfo(
        files = depset(outputs),
        runfiles = ctx.runfiles(files = outputs),
    )]

windows_runtime_dlls = rule(
    implementation = _windows_runtime_dlls_impl,
    attrs = {
        "deps": attr.label_list(
            default = [
                "@sulfur_sdk//:sulfur_network",
                "@wardrobe_sdk//:wardrobe_shared",
            ],
            doc = "Targets whose runfiles already carry the Windows runtime DLLs.",
        ),
        "data": attr.label_list(
            allow_files = True,
            default = ["@wardrobe_sdk//:wardrobe_shared_runfiles"],
            doc = "Additional runtime files; `.dll` entries are staged beside the executables.",
        ),
        "_windows": attr.label(default = "@platforms//os:windows"),
    },
)
