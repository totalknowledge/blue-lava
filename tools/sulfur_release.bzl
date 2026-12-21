"""@sulfur_sdk: the Sulfur SDK in external/sulfur, updated from the latest official Sulfur release.

Each time Bazel fetches this repository (the first build in a new Bazel server, or after
external/sulfur/VERSION changes) it asks GitHub for the latest Sulfur release. A release whose version
is newer than external/sulfur/VERSION is downloaded, checked against its published SHA-256 and
installed with tools/acquire-sulfur.sh. An SDK of the same or a newer version, such as one built
locally and acquired from ../sulfur/dist, is kept.

On Windows the native build uses the matching tagged Sulfur source module unless
an SDK is already staged. The Windows release archive supplies the license notices.
"""

load("//tools:sdks.bzl", "windows_sulfur")

_LATEST_RELEASE_API = "https://api.github.com/repos/totalknowledge/sulfur/releases/latest"
_ARCHIVE_NAME = "sulfur-linux-x86_64.tar.gz"
_SELECTOR_RELEASE = "0.26.1221"
_SELECTOR_SHA256 = "3a276ab58f974a9e37c04ba5eb8e6a979e608e57d13b8bf002530c4931a76fc8"

def _version_numbers(version):
    numbers = []
    for part in version.strip().removeprefix("v").split("."):
        if not part.isdigit():
            return None
        numbers.append(int(part))
    return numbers

def _modular_subsystems(manifest_text):
    manifest = json.decode(manifest_text)
    return [entry["subsystem"] for entry in manifest.get("libraries", []) if entry.get("model") == "modular"]

def _asset_url(release, name):
    for asset in release.get("assets", []):
        if asset.get("name") == name:
            return asset["browser_download_url"]
    fail("Sulfur release %s has no '%s' asset." % (release["tag_name"], name))

def _install_release(rctx, release, release_version, sdk_path, installed_subsystems):
    rctx.report_progress("Downloading Sulfur %s" % release_version)
    if release_version == _SELECTOR_RELEASE:
        url = "https://github.com/totalknowledge/sulfur/releases/download/v%s/%s" % (release_version, _ARCHIVE_NAME)
        archive_sha256 = _SELECTOR_SHA256
    else:
        url = _asset_url(release, _ARCHIVE_NAME)
        rctx.download(url = _asset_url(release, _ARCHIVE_NAME + ".sha256"), output = "release/archive.sha256")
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
        if subsystem not in _modular_subsystems(rctx.read(distribution.get_child("manifest.json")))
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

def _sulfur_release_repository_impl(rctx):
    sdk_path = rctx.workspace_root.get_child("external").get_child("sulfur")
    if "windows" in rctx.os.name:
        if sdk_path.get_child("BUILD.bazel").exists:
            rctx.symlink(sdk_path, ".")
        else:
            windows_sulfur(rctx)
        return
    if sdk_path.exists:
        sdk_path = sdk_path.realpath
    installed_version_file = sdk_path.get_child("VERSION")
    installed_version = rctx.read(installed_version_file, watch = "no").strip() if installed_version_file.exists else None

    rctx.report_progress("Checking the latest Sulfur release")
    lookup = rctx.download(url = _LATEST_RELEASE_API, output = "latest-release.json", allow_fail = True)
    release = None
    release_version = _SELECTOR_RELEASE
    if lookup.success:
        release = json.decode(rctx.read("latest-release.json"))
        rctx.delete("latest-release.json")
        release_version = release["tag_name"].removeprefix("v")
    else:
        # GitHub can rate-limit release discovery independently of asset downloads.
        print("WARNING: Sulfur release lookup failed. Checking the pinned selector release.")
    minimum = _version_numbers(_SELECTOR_RELEASE)
    release_numbers = _version_numbers(release_version)
    if release_numbers == None or release_numbers < minimum:
        fail("The Designer file selector requires Sulfur %s or newer." % _SELECTOR_RELEASE)
    installed_numbers = _version_numbers(installed_version) if installed_version != None else None
    if installed_numbers == None or release_numbers > installed_numbers:
        installed_subsystems = []
        if installed_numbers != None:
            installed_subsystems = _modular_subsystems(rctx.read(sdk_path.get_child("manifest.json"), watch = "no"))
        _install_release(rctx, release, release_version, sdk_path, installed_subsystems)

    resolved = _version_numbers(rctx.read(installed_version_file))
    if resolved == None or resolved < minimum:
        fail("The installed Sulfur SDK lacks the file selector. Required version: " + _SELECTOR_RELEASE)
    for entry in sdk_path.readdir():
        rctx.symlink(entry, entry.basename)

sulfur_release_repository = repository_rule(
    implementation = _sulfur_release_repository_impl,
    local = True,
)
