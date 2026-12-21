"""Package Bazel release outputs and exercise the extracted distributions."""

import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

WINDOWS = os.name == "nt"
PLATFORM = "windows-x86_64" if WINDOWS else "linux-x86_64"
EXE = ".exe" if WINDOWS else ""
BUILD = Path("bazel-bin")
DIST = Path("dist")
VERSION = re.search(r'version = "([\d.]+)"', Path("MODULE.bazel").read_text())[1]
PLAYER = ["player/bluelava-player", "player/bluelava-player-headless"]
ADMIN = ["admin/bluelava-admin"]
SERVER = ["server/bluelava-server"]
CLI = ["cli/bluelavacli", "player/bluelava-player-dev", "player/bluelava-player-dev-headless"] + PLAYER + ADMIN
DESIGNER = ["designer/bluelava-designer"] + CLI
PACKAGES = {
    "sdk": [], "player": PLAYER, "server": SERVER, "server-admin": ADMIN,
    "cli": CLI, "designer": DESIGNER, "sdk-layout": DESIGNER + SERVER,
}


def copy(source, destination):
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(source, destination)


def digest(path):
    with path.open("rb") as stream:
        checksum = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            checksum.update(chunk)
        return checksum.hexdigest()


def checksum(archive):
    Path(str(archive) + ".sha256").write_text(f"{digest(archive)}  {archive.name}\n")


def tracked_files(*folders):
    paths = subprocess.check_output(["git", "ls-files", "-z", "--", *folders]).decode()
    return [Path(name) for name in paths.split("\0") if name]


def sdk(root):
    for source in tracked_files("include", "application", "core", "modules", "integrations"):
        if source.parts[0] == "include":
            copy(source, root / source)
        elif "source" in source.parts and source.suffix in (".d", ".c"):
            if not source.stem.endswith("_test") and source.stem != "testing":
                relative = Path(*source.parts[source.parts.index("source") + 1:])
                copy(source, root / "import" / relative)
    for folder in ("application", "core", "modules", "integrations"):
        libraries = list((BUILD / folder).rglob("*.lib" if WINDOWS else "*.a"))
        if not libraries:
            raise RuntimeError(f"Missing {folder} release libraries")
        for library in libraries:
            if "network_testing" not in library.name and ".runfiles" not in str(library):
                copy(library, root / "lib/bluelava" / library.relative_to(BUILD))


def runfiles(binary):
    manifest = Path(str(binary) + ".runfiles_manifest")
    for line in manifest.read_text(encoding="utf-8").splitlines():
        name, _, target = line.partition(" ")
        if target:
            yield name, Path(target)


def linux_runtime(root, binaries):
    artifacts = {}
    for name, path in runfiles(BUILD / CLI[0]):
        if name.endswith("/redistribution-notices.json"):
            origin = path.resolve().parent
            for relative, record in json.loads(path.read_text())["artifacts"].items():
                artifacts[relative] = origin, record

    required = set()
    for binary in binaries:
        for name, path in runfiles(binary):
            if name.endswith((".so.0", "/libwardrobe-client.so", "/sulfur-embed-javascript-worker",
                              "/sulfur-embed-webassembly-worker")):
                required.add(f"{path.parent.name}/{path.name}")
        dynamic = subprocess.check_output(["readelf", "-d", binary], text=True)
        for name in re.findall(r"NEEDED.*?\[(lib(?:sulfur-|wardrobe-).*?)\]", dynamic):
            required.add("lib/" + name)

    selected = {}
    for relative in sorted(required):
        origin, record = artifacts[relative]
        path = origin / relative
        if digest(path) != record["sha256"]:
            raise RuntimeError(f"SDK checksum mismatch for {path}")
        copy(path, root / relative)
        for notice in record["notices"]:
            source = origin / notice["path"]
            if not source.resolve().is_relative_to(origin):
                raise ValueError(f"Invalid notice path {source}")
            copy(source, root / notice["path"])
        selected[relative] = record
    (root / "redistribution-notices.json").write_text(json.dumps({"format": 1, "artifacts": selected}))


def windows_runtime(root, binaries):
    for folder in {binary.parent for binary in binaries}:
        for dll in folder.glob("*.dll"):
            copy(dll, root / "bin" / dll.name)
    notices = Path("external/notices/sulfur-0.26.1219-windows-x86_64/share/sulfur/licenses")
    shutil.copytree(notices, root / "bin/notices")
    wardrobe = next(path for name, path in runfiles(BUILD / "cli/bluelavacli.exe")
                    if name.endswith("wardrobe_sdk/LICENSE"))
    copy(wardrobe, root / "LICENSE")
    copy(notices / "curl-COPYING", root / "COPYING.txt")
    for binary in binaries:
        if binary.name.startswith("bluelava-player") and "-dev" not in binary.name:
            records = [{"component": "Sulfur", "path": "notices/" + path.name}
                       for path in sorted(notices.iterdir()) if path.is_file()]
            data = {"format": 1, "artifacts": {binary.name: {"sha256": digest(binary), "notices": records}}}
            (root / "bin" / (binary.name + ".notices.json")).write_text(json.dumps(data))


def stage(root, package, programs):
    (root / "share/bluelava").mkdir(parents=True)
    (root / "share/bluelava/VERSION").write_text(VERSION + "\n")
    for name in ("LICENSE.md", "LICENSES/MIT.txt", "project.md"):
        copy(name, root / name)
    if package in ("sdk", "sdk-layout"):
        sdk(root)
    if package == "sdk-layout":
        for path in tracked_files("examples"):
            copy(path, root / path)
    if PLAYER[0] in programs:
        for path in tracked_files("resources/branding"):
            copy(path, root / "share/bluelava" / path)
    if CLI[0] in programs:
        copy("LICENSES/GPL-3.0-or-later.txt", root / "LICENSES/GPL-3.0-or-later.txt")
        for _, source in runfiles(BUILD / (CLI[0] + EXE)):
            if source.name in ("glslc" + EXE, "spirv-val" + EXE,
                               "SPIRV-Tools.dll", "SPIRV-Tools-opt.dll", "shaderc.dll"):
                copy(source, root / "bin" / source.name)
    binaries = [BUILD / (program + EXE) for program in programs]
    for binary in binaries:
        copy(binary, root / "bin" / binary.name)
    if binaries:
        if WINDOWS:
            windows_runtime(root, binaries)
        else:
            linux_runtime(root, binaries)


def verify(root, package, programs):
    def run(name, *args):
        binary = root / "bin" / (name + EXE)
        result = subprocess.run([binary, *args], cwd=root, stdout=subprocess.PIPE, text=True, timeout=120)
        if WINDOWS and result.returncode == 0xC0000135:
            print("Available DLLs:", [path.name for path in binary.parent.glob("*.dll")])
            if shutil.which("llvm-readobj"):
                imports = subprocess.check_output(["llvm-readobj", "--coff-imports", binary], text=True)
                print("Imported DLLs:", re.findall(r"Name: (.*)", imports))
        result.check_returncode()
        return result.stdout

    for program in programs:
        run(Path(program).name, "--help")
    if package in ("sdk", "sdk-layout"):
        for item in ("include/bluelava/module.h", "import/bluelava/core/package.d",
                     "lib/bluelava/core/" + ("bluelava_core.lib" if WINDOWS else "libbluelava_core.a")):
            if not (root / item).is_file():
                raise RuntimeError(f"Missing SDK file {item}")
    if PLAYER[1] in programs:
        run("bluelava-player-headless", "--frames", "2")
    if CLI[0] in programs:
        if VERSION not in run("bluelavacli", "version"):
            raise ValueError("CLI and Bazel module versions differ")
        for tool in ("glslc", "spirv-val"):
            run(tool, "--version")
    if package == "sdk-layout":
        for example in ("classic-chess", "platformer", "causal-horizon"):
            run("bluelavacli", "validate", "examples/" + example)
        game = root / "examples/causal-horizon"
        run("bluelavacli", "build", game)
        verify_bundle(game / "bundle", "causal-horizon", game / "README.md")

        headless = root / "headless"
        source = headless / "project/game"
        source.mkdir(parents=True)
        (source / "manifest.json").write_text(json.dumps({
            "identifier": "headless", "title": "Headless", "version": "1.0.0",
            "packageKind": "game", "license": "MIT", "supportedEnvironments": ["headless"],
        }))
        copy(game / "README.md", headless / "README.md")
        run("bluelavacli", "build", headless, "--headless", "--no-readme")
        verify_bundle(headless / "bundle", "headless", None)


def verify_bundle(bundle, name, readme):
    for required in ("licenses/BLUE-LAVA-MIT.txt", "licenses/THIRD-PARTY-NOTICES.txt"):
        if not (bundle / required).is_file():
            raise RuntimeError(f"Missing production bundle file {required}")
    if not (bundle / "content/game").is_dir() or (bundle / "bundle.json").exists():
        raise RuntimeError(f"Unexpected game bundle layout in {bundle}")
    for tool in ("bluelava-admin", "bluelavacli", "bluelava-designer", "glslc", "spirv-val"):
        if list(bundle.rglob(tool + EXE)):
            raise RuntimeError(f"Unexpected executable in production bundle: {tool}")
    included = bundle / "README.md"
    if readme is None:
        if included.exists():
            raise RuntimeError("README.md included despite --no-readme")
    elif included.read_bytes() != readme.read_bytes():
        raise RuntimeError("Bundled README.md differs from project README.md")
    if WINDOWS:
        if list(bundle.glob("*.dll")):
            raise RuntimeError("DLLs must be in lib/")
        for library in ("libcurl-x64.dll", "wardrobe_c.dll", "lib.manifest"):
            if not (bundle / "lib" / library).is_file():
                raise RuntimeError(f"Missing runtime dependency {library}")
    with tempfile.TemporaryDirectory() as work:
        detached = Path(work) / "Installed Game"
        shutil.move(bundle, detached)
        args = ["--frames", "2"] if name == "headless" else ["--help"]
        result = subprocess.run([detached / (name + EXE), *args], cwd=work,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30)
        if result.returncode or (name == "headless" and "bundled mode" not in result.stdout):
            raise RuntimeError(f"{name} failed ({result.returncode}): {result.stdout}")


def main():
    if os.environ.get("GITHUB_REF_TYPE") == "tag" and os.environ["GITHUB_REF_NAME"] != "v" + VERSION:
        raise ValueError("Release tag and Bazel module versions differ")
    DIST.mkdir(exist_ok=True)
    for package, programs in PACKAGES.items():
        name = f"bluelava-{package}-{PLATFORM}"
        print(f"Building {name}", flush=True)
        with tempfile.TemporaryDirectory() as work:
            root = Path(work) / name
            stage(root, package, programs)
            archive = Path(shutil.make_archive(str(DIST / name), "zip" if WINDOWS else "gztar", work, name))
            checksum(archive)
            extracted = Path(work) / "verify"
            shutil.unpack_archive(archive, extracted)
            verify(extracted / name, package, programs)
    if not WINDOWS:
        source = DIST / "bluelava-source.tar.gz"
        subprocess.run(["git", "archive", "--prefix=bluelava-" + VERSION + "/", "-o", source, "HEAD"], check=True)
        checksum(source)


if __name__ == "__main__":
    main()
