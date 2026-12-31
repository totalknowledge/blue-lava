"""@sulfur_sdk: the Sulfur SDK in external/sulfur, updated from the latest official Sulfur release.

Each time Bazel fetches this repository (the first build in a new Bazel server, or after
external/sulfur/VERSION changes) it asks GitHub for the latest Sulfur release. A release whose version
is newer than external/sulfur/VERSION is downloaded, checked against its published SHA-256 and
installed. An SDK of the same or a newer version, such as one built locally and acquired from
../sulfur/dist, is kept.
"""

_LATEST_RELEASE_API = "https://api.github.com/repos/totalknowledge/sulfur/releases/latest"
_LINUX_ARCHIVE = "sulfur-linux-x86_64.tar.gz"
_WINDOWS_ARCHIVE = "sulfur-windows-x86_64.zip"
_SELECTOR_RELEASE = "0.26.1231"
_LINUX_SELECTOR_SHA256 = "d394df85d4da271c370bc11f08533b29cf5f8259cb17de49cdf28c0102c85844"
_WINDOWS_SELECTOR_SHA256 = "6c85e0fb8b461783b8811b3e537f44a90b17c1ef32f49a18ac0970c1157998e4"

def _version_numbers(version):
    numbers = []
    for part in version.strip().removeprefix("v").split("."):
        if not part.isdigit():
            return None
        numbers.append(int(part))
    return numbers

def _sdk_subsystems(manifest_text):
    manifest = json.decode(manifest_text)
    included = manifest.get("included_subsystems")
    if included:
        return included
    return [entry["subsystem"] for entry in manifest.get("libraries", []) if entry.get("model") == "modular"]

def _asset_url(release, name):
    for asset in release.get("assets", []):
        if asset.get("name") == name:
            return asset["browser_download_url"]
    fail("Sulfur release %s has no '%s' asset." % (release["tag_name"], name))

def _target(subsystem):
    return "sulfur_" + subsystem.replace("-", "_")

def _windows_sdk_build(manifest_text):
    manifest = json.decode(manifest_text)
    libraries = [entry for entry in manifest.get("libraries", []) if entry.get("subsystem") != "monolithic"]
    if not any([entry["subsystem"] == "core" for entry in libraries]):
        fail("Windows Sulfur SDK manifest lists no sulfur-core library.")

    requirements = {entry["subsystem"]: list(entry.get("requires", [])) for entry in libraries}

    def required_closure(subsystem):
        closure = []
        pending = [subsystem]
        index = 0
        for _ in range(64):
            if index >= len(pending):
                break
            current = pending[index]
            index += 1
            if current not in closure:
                closure.append(current)
                pending.extend(requirements.get(current, []))
        return closure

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
        "    srcs = [],",
        ")",
        "",
        "filegroup(",
        '    name = "redistribution_notices",',
        '    srcs = glob(["share/sulfur/licenses/**"]),',
        ")",
    ]

    third_party = []
    seen = {}
    for entry in libraries:
        for item in entry.get("link", []):
            if item.startswith("lib/") and item not in seen:
                seen[item] = True
                third_party.append(item)
    for path in third_party:
        name = path.split("/")[-1].replace(".", "_").replace("-", "_")
        lines += [
            "",
            "cc_import(",
            '    name = "%s",' % name,
            '    static_library = "%s",' % path,
            ")",
        ]

    by_subsystem = {entry["subsystem"]: entry for entry in libraries}
    for entry in libraries:
        name = _target(entry["subsystem"])
        closure = required_closure(entry["subsystem"])
        linkopts = []
        runtime = []
        third_party_deps = []
        for subsystem in closure:
            member = by_subsystem[subsystem]
            for item in member.get("link", []):
                if item.startswith("lib/"):
                    dep = ":" + item.split("/")[-1].replace(".", "_").replace("-", "_")
                    if dep not in third_party_deps:
                        third_party_deps.append(dep)
                elif item not in linkopts:
                    linkopts.append(item)
            for item in member.get("runtime", []):
                if item not in runtime:
                    runtime.append(item)
        lines += [
            "",
            "cc_import(",
            '    name = "%s_library",' % name,
            '    static_library = "%s",' % entry["static"],
            "    alwayslink = True,",
            ")",
            "",
            "cc_library(",
            '    name = "%s",' % name,
            "    deps = [",
            '        ":sulfur_headers",',
        ]
        lines += ['        ":%s_library",' % _target(subsystem) for subsystem in closure]
        lines += ['        "%s",' % dep for dep in third_party_deps]
        lines += [
            "    ],",
            "    linkopts = %s," % linkopts,
            "    data = %s," % runtime,
            ")",
            "",
            "filegroup(",
            '    name = "%s_runfiles",' % name,
            "    srcs = %s," % runtime,
            ")",
        ]
    return "\n".join(lines) + "\n"

def _install_linux_release(rctx, release, release_version, sdk_path, installed_subsystems):
    rctx.report_progress("Downloading Sulfur %s" % release_version)
    if release_version == _SELECTOR_RELEASE:
        url = "https://github.com/totalknowledge/sulfur/releases/download/v%s/%s" % (release_version, _LINUX_ARCHIVE)
        archive_sha256 = _LINUX_SELECTOR_SHA256
    else:
        url = _asset_url(release, _LINUX_ARCHIVE)
        rctx.download(url = _asset_url(release, _LINUX_ARCHIVE + ".sha256"), output = "release/archive.sha256")
        archive_sha256 = rctx.read("release/archive.sha256").split(" ")[0].strip()
    rctx.download_and_extract(
        url = url,
        output = "release/extracted",
        sha256 = archive_sha256,
        type = "tar.gz",
    )
    top_level = rctx.path("release/extracted").readdir()
    if len(top_level) != 1:
        fail("Sulfur release %s archive must contain one top-level directory." % release_version)
    distribution = top_level[0]

    missing = [
        subsystem
        for subsystem in installed_subsystems
        if subsystem not in _sdk_subsystems(rctx.read(distribution.get_child("manifest.json")))
    ]
    if missing:
        print(("WARNING: Sulfur release %s is newer than the SDK in external/sulfur but lacks its " +
               "libraries %s; keeping the installed SDK.") % (release_version, ", ".join(missing)))
        rctx.delete("release")
        return

    rctx.symlink(distribution, "release/source/dist")
    result = rctx.execute([
        rctx.which("bash"),
        str(rctx.path(Label("//tools:acquire-sulfur.sh"))),
        "--source",
        str(rctx.path("release/source")),
        "--destination",
        str(sdk_path),
    ])
    rctx.delete("release")
    if result.return_code != 0:
        fail("Installing Sulfur release %s failed:\n%s%s" % (release_version, result.stdout, result.stderr))
    print("Installed Sulfur release %s in external/sulfur." % release_version)

def _install_windows_release(rctx, release, release_version, sdk_path):
    _ = sdk_path
    rctx.report_progress("Downloading Sulfur %s" % release_version)
    if release_version == _SELECTOR_RELEASE:
        url = "https://github.com/totalknowledge/sulfur/releases/download/v%s/%s" % (release_version, _WINDOWS_ARCHIVE)
        archive_sha256 = _WINDOWS_SELECTOR_SHA256
    else:
        url = _asset_url(release, _WINDOWS_ARCHIVE)
        rctx.download(url = _asset_url(release, _WINDOWS_ARCHIVE + ".sha256"), output = "sulfur-download/archive.sha256")
        archive_sha256 = rctx.read("sulfur-download/archive.sha256").split(" ")[0].strip()
    rctx.download_and_extract(
        url = url,
        output = "sulfur-download/extracted",
        sha256 = archive_sha256,
        type = "zip",
    )
    top_level = rctx.path("sulfur-download/extracted").readdir()
    if len(top_level) != 1:
        fail("Sulfur release %s archive must contain one top-level directory." % release_version)
    distribution = top_level[0]
    result = rctx.execute([
        "powershell",
        "-NoProfile",
        "-Command",
        "Copy-Item -Path (Join-Path '%s' '*') -Destination . -Recurse -Force" % str(distribution).replace("'", "''"),
    ])
    rctx.delete("sulfur-download")
    if result.return_code != 0:
        fail("Installing Sulfur release %s failed:\n%s%s" % (release_version, result.stdout, result.stderr))
    print("Installed Sulfur release %s." % release_version)

def _lookup_release(rctx):
    if rctx.getenv("BLUELAVA_PIN_SULFUR") == "1":
        return None, _SELECTOR_RELEASE
    rctx.report_progress("Checking the latest Sulfur release")
    lookup = rctx.download(url = _LATEST_RELEASE_API, output = "latest-release.json", allow_fail = True)
    release = None
    release_version = _SELECTOR_RELEASE
    if lookup.success:
        release = json.decode(rctx.read("latest-release.json"))
        rctx.delete("latest-release.json")
        release_version = release["tag_name"].removeprefix("v")
    else:
        print("WARNING: Sulfur release lookup failed. Checking the pinned selector release.")
    minimum = _version_numbers(_SELECTOR_RELEASE)
    release_numbers = _version_numbers(release_version)
    if release_numbers == None or release_numbers < minimum:
        fail("Blue Lava requires Sulfur %s or newer." % _SELECTOR_RELEASE)
    return release, release_version

def _sulfur_release_repository_impl(rctx):
    windows = "windows" in rctx.os.name
    if windows:
        release, release_version = _lookup_release(rctx)
        _install_windows_release(rctx, release, release_version, None)
        resolved = _version_numbers(rctx.read("VERSION"))
        if resolved == None or resolved < _version_numbers(_SELECTOR_RELEASE):
            fail("The installed Sulfur SDK is too old. Required version: " + _SELECTOR_RELEASE)
        rctx.file("BUILD.bazel", _windows_sdk_build(rctx.read("manifest.json")))
        return

    sdk_path = rctx.workspace_root.get_child("external").get_child("sulfur")
    if sdk_path.exists:
        sdk_path = sdk_path.realpath
    installed_version_file = sdk_path.get_child("VERSION")
    installed_version = rctx.read(installed_version_file, watch = "no").strip() if installed_version_file.exists else None

    release, release_version = _lookup_release(rctx)
    installed_numbers = _version_numbers(installed_version) if installed_version != None else None
    release_numbers = _version_numbers(release_version)
    if installed_numbers != None and installed_numbers > release_numbers and rctx.getenv("BLUELAVA_PIN_SULFUR") == "1":
        fail("Release builds require exactly Sulfur %s, found %s." % (_SELECTOR_RELEASE, installed_version))
    if installed_numbers == None or release_numbers > installed_numbers:
        installed_subsystems = []
        if installed_numbers != None:
            installed_subsystems = _sdk_subsystems(rctx.read(sdk_path.get_child("manifest.json"), watch = "no"))
        _install_linux_release(rctx, release, release_version, sdk_path, installed_subsystems)

    resolved = _version_numbers(rctx.read(installed_version_file))
    if resolved == None or resolved < _version_numbers(_SELECTOR_RELEASE):
        fail("The installed Sulfur SDK is too old. Required version: " + _SELECTOR_RELEASE)
    for entry in sdk_path.readdir():
        rctx.symlink(entry, entry.basename)

sulfur_release_repository = repository_rule(
    implementation = _sulfur_release_repository_impl,
    local = True,
)
