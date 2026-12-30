"""Package Bazel release outputs and exercise the extracted distributions."""

import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import tempfile

WINDOWS = os.name == "nt"
PLATFORM = "windows-x86_64" if WINDOWS else "linux-x86_64"
EXE = ".exe" if WINDOWS else ""
BUILD = Path("bazel-bin")
DIST = Path("dist")
VERSION = re.search(r'version = "([\d.]+)"', Path("MODULE.bazel").read_text())[1]
LANGUAGES = [] if WINDOWS else ["webassembly", "javascript", "python", "java"]
PLAYER = ["player/bluelava-player", "player/bluelava-player-headless"]
ADMIN = ["admin/bluelava-admin"]
SERVER = ["server/bluelava-server"]
CLI = ["cli/bluelavacli", "player/bluelava-player-dev", "player/bluelava-player-dev-headless"] + PLAYER + ADMIN
DESIGNER = ["designer/bluelava-designer"] + CLI
WINDOWED = {"bluelava-designer.exe", "bluelava-player.exe", "bluelava-player-dev.exe"}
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


def language_files(language):
    return [f"lib/libsulfur-embed-{language}.so.0", f"libexec/sulfur-embed-{language}-worker"]


def sdk_artifacts():
    artifacts = {}
    for name, path in runfiles(BUILD / CLI[0]):
        if name.endswith("/redistribution-notices.json"):
            origin = path.resolve().parent
            for relative, record in json.loads(path.read_text())["artifacts"].items():
                artifacts[relative] = origin, record
    return artifacts


def linux_runtime(root, binaries):
    required = set()
    for binary in binaries:
        for name, path in runfiles(binary):
            if name.endswith((".so.0", "/libwardrobe-client.so")):
                required.add(f"{path.parent.name}/{path.name}")
        dynamic = subprocess.check_output(["readelf", "-d", binary], text=True)
        for name in re.findall(r"NEEDED.*?\[(lib(?:sulfur-|wardrobe-).*?)\]", dynamic):
            required.add("lib/" + name)
    copy_artifacts(root, required.difference(*map(language_files, LANGUAGES)))


def copy_artifacts(root, required):
    artifacts = sdk_artifacts()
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
            if notice["path"] == "LICENSE":
                notice["path"] = "LICENSES/WARDROBE-LICENSE.txt"
            elif notice["path"].startswith("licenses/"):
                notice["path"] = "LICENSES/wardrobe/" + notice["path"][len("licenses/"):]
            elif notice["path"].startswith("share/sulfur/licenses/"):
                notice["path"] = "LICENSES/sulfur/" + notice["path"][len("share/sulfur/licenses/"):]
            copy(source, root / notice["path"])
        selected[relative] = record
    (root / "redistribution-notices.json").write_text(json.dumps({"format": 1, "artifacts": selected}))


def stage_language(root, language):
    copy_artifacts(root / "languages" / language, language_files(language))


def package_language(language):
    name = f"bluelava-{language}-{PLATFORM}"
    print(f"Building {name}", flush=True)
    with tempfile.TemporaryDirectory() as work:
        stage_language(Path(work), language)
        archive = Path(shutil.make_archive(str(DIST / name), "gztar", work, "languages"))
    checksum(archive)


def windows_runtime(root, binaries):
    # Windows resolves startup imports beside the real program. The bin launchers
    # forward arguments and exit status without adding the SDK to PATH.
    runtime = root / "lib"
    for folder in {binary.parent for binary in binaries}:
        for dll in folder.glob("*.dll"):
            copy(dll, runtime / dll.name)
    branded = []
    for binary in sorted(runtime.glob("*.exe")):
        launcher = root / "bin" / binary.name
        stub = "windows-gui-launcher.exe" if binary.name in WINDOWED else "windows-launcher.exe"
        copy(BUILD / "tools" / stub, launcher)
        if binary.name.startswith("bluelava"):
            branded.extend([launcher, binary])
    for path in branded:
        path.chmod(stat.S_IWRITE | stat.S_IREAD)
    subprocess.run([BUILD / "cooking/release-icons.exe", "resources/branding/icon.png", *branded],
                   check=True, timeout=60)

    notices = Path("external/notices/sulfur-0.26.1229-windows-x86_64/share/sulfur/licenses")
    wardrobe = next(path for name, path in runfiles(BUILD / "cli/bluelavacli.exe")
                    if name.endswith("wardrobe_sdk/LICENSE"))
    copy(wardrobe, root / "LICENSES/WARDROBE-LICENSE.txt")
    copy(notices / "curl-COPYING", root / "LICENSES/curl-COPYING.txt")
    records = []
    for path in sorted(notices.iterdir()):
        if path.is_file() and path.name != "curl-COPYING":
            destination = "LICENSES/sulfur/" + path.name
            copy(path, root / destination)
            records.append({"component": "Sulfur", "path": destination})

    artifacts = {}
    for path in sorted(runtime.iterdir()):
        if path.name.lower() in ("libcurl-x64.dll", "wardrobe_c.dll"):
            curl = path.name.lower() == "libcurl-x64.dll"
            filename = "curl-COPYING.txt" if curl else "WARDROBE-LICENSE.txt"
            entries = [{"component": "curl" if curl else "Wardrobe",
                        "path": "LICENSES/" + filename, "separate": filename}]
        elif path.name in ("bluelava-player.exe", "bluelava-player-headless.exe"):
            entries = records
        else:
            continue
        artifacts["lib/" + path.name] = {"sha256": digest(path), "notices": entries}
    (root / "redistribution-notices.json").write_text(json.dumps({"format": 1, "artifacts": artifacts}))


def linux_desktop(root, programs):
    for program, component in (("designer/bluelava-designer", "Designer"), (PLAYER[0], "Player"),
                               (ADMIN[0], "Admin")):
        if program not in programs:
            continue
        name = "com.totalknowledge.BlueLava." + component
        copy("resources/branding/icon.png", root / "share/icons/hicolor/256x256/apps" / (name + ".png"))
        path = root / "share/applications" / (name + ".desktop")
        path.parent.mkdir(parents=True, exist_ok=True)
        hidden = "NoDisplay=true\n" if component == "Admin" else ""
        path.write_text(f"[Desktop Entry]\nType=Application\nName=Blue Lava {component}\n"
                        f'Exec="{Path(program).name}"\nIcon={name}\nTerminal=false\n'
                        f"Categories=Development;\n{hidden}")


def stage(root, package, programs):
    (root / "share/bluelava").mkdir(parents=True)
    (root / "share/bluelava/VERSION").write_text(VERSION + "\n")
    copy("project.md", root / "README.md")
    for name in ("LICENSE.md", "LICENSES/MIT.txt"):
        copy(name, root / name)
    if package in ("sdk", "sdk-layout"):
        sdk(root)
    if package == "sdk-layout":
        for path in tracked_files("examples"):
            copy(path, root / path)
        for language in LANGUAGES:
            stage_language(root, language)
    if PLAYER[0] in programs or ADMIN[0] in programs:
        for path in tracked_files("resources/branding", "resources/fonts"):
            copy(path, root / "share/bluelava" / path)
    programs_dir = root / ("lib" if WINDOWS else "bin")
    if CLI[0] in programs:
        copy("LICENSES/GPL-3.0-or-later.txt", root / "LICENSES/GPL-3.0-or-later.txt")
        for _, source in runfiles(BUILD / (CLI[0] + EXE)):
            if source.name in ("glslc" + EXE, "spirv-val" + EXE,
                               "SPIRV-Tools.dll", "SPIRV-Tools-opt.dll", "shaderc.dll"):
                copy(source, programs_dir / source.name)
    binaries = [BUILD / (program + EXE) for program in programs]
    for binary in binaries:
        copy(binary, programs_dir / binary.name)
    if binaries:
        if WINDOWS:
            windows_runtime(root, binaries)
            if PLAYER[0] in programs:
                copy("cooking/install.cmd", root / "install.cmd")
        else:
            linux_runtime(root, binaries)
            linux_desktop(root, programs)
            if (root / "share/applications").is_dir():
                copy("cooking/install.sh", root / "install.sh")
                (root / "install.sh").chmod(0o755)


def check_windows_subsystem(path, windowed):
    # The PE optional header stores the subsystem at offset 68 for both PE32 and PE32+.
    with path.open("rb") as stream:
        stream.seek(0x3C)
        header = int.from_bytes(stream.read(4), "little")
        stream.seek(header + 24 + 68)
        subsystem = int.from_bytes(stream.read(2), "little")
    if subsystem != (2 if windowed else 3):
        raise RuntimeError(f"Unexpected Windows subsystem {subsystem} in {path}")


def windows_icon(path):
    import ctypes
    from ctypes import wintypes

    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    def api(name, result, *args):
        function = getattr(kernel, name)
        function.argtypes, function.restype = args, result
        return function

    handle = wintypes.HANDLE
    load = api("LoadLibraryExW", handle, wintypes.LPCWSTR, handle, wintypes.DWORD)
    find = api("FindResourceW", handle, handle, handle, handle)
    size = api("SizeofResource", wintypes.DWORD, handle, handle)
    resource = api("LoadResource", handle, handle, handle)
    lock = api("LockResource", handle, handle)
    free = api("FreeLibrary", wintypes.BOOL, handle)
    module = load(str(path), None, 2)
    if not module:
        raise ctypes.WinError(ctypes.get_last_error())
    try:
        images = []
        for index, width in enumerate((16, 24, 32, 48, 64, 128, 256), 1):
            item = find(module, index, 3)
            address = lock(resource(module, item)) if item else None
            if not address:
                raise RuntimeError(f"Missing icon {index} in {path}")
            data = ctypes.string_at(address, size(module, item))
            if not data.startswith(b"\x89PNG\r\n\x1a\n") or int.from_bytes(data[16:20], "big") != width:
                raise RuntimeError(f"Invalid {width}px icon in {path}")
            images.append(data)
        if not find(module, 1, 14):
            raise RuntimeError(f"Missing icon group in {path}")
        return images
    finally:
        if not free(module):
            raise ctypes.WinError(ctypes.get_last_error())


def check_desktop(share, component, executable):
    name = "com.totalknowledge.BlueLava." + component
    path = share / "applications" / (name + ".desktop")
    entries = path.read_text().splitlines()
    if "[Desktop Entry]" not in entries or f"Icon={name}" not in entries or not any(
            line in entries for line in (f"Exec={executable}", f'Exec="{executable}"')):
        raise RuntimeError(f"Incorrect launcher {path}")
    if shutil.which("desktop-file-validate"):
        subprocess.run(["desktop-file-validate", path], check=True)
    icon = share / "icons/hicolor/256x256/apps" / (name + ".png")
    if not icon.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"):
        raise RuntimeError(f"Missing PNG icon {icon}")


def check_linux_install(root, programs):
    with tempfile.TemporaryDirectory() as work:
        home = Path(work)
        desktop = home / "Desktop"
        desktop.mkdir()
        data = home / "user data"
        env = dict(os.environ, HOME=work, XDG_CONFIG_HOME=work, XDG_DATA_HOME=str(data))
        subprocess.run([root / "install.sh"], cwd=home, env=env, check=True)
        for component in ("Player", "Designer", "Admin"):
            executable = "bluelava-" + component.lower()
            if not any(Path(program).name == executable for program in programs):
                continue
            check_desktop(data, component, root / "bin" / executable)
            shortcut = desktop / f"com.totalknowledge.BlueLava.{component}.desktop"
            if shortcut.exists() != (component != "Admin"):
                raise RuntimeError(f"Unexpected desktop shortcuts for {component}")


def check_windows_install(root, targets):
    # The shell can expand the runner's 8.3 TEMP path when saving the shortcut.
    def points_to_target(path, target):
        path = Path(os.path.expandvars(path.strip('"')))
        return path.is_file() and path.samefile(target)

    # Direct shortcuts to an isolated folder, leaving the builder's desktop untouched.
    with tempfile.TemporaryDirectory() as work:
        subprocess.run(["cmd.exe", "/d", "/c", "install.cmd", work], cwd=root, check=True)
        if {p.stem for p in Path(work).glob("*.lnk")} != set(targets):
            raise RuntimeError(f"Unexpected shortcuts for {root}")
        for name, target in targets.items():
            shortcut = Path(work) / (name + ".lnk")
            output = subprocess.check_output([
                "powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
                "$ErrorActionPreference = 'Stop'; "
                "[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); "
                "$link = (New-Object -ComObject WScript.Shell).CreateShortcut($env:BL_LINK); "
                "ConvertTo-Json -Compress -InputObject @($link.TargetPath, $link.IconLocation)"
            ], env=dict(os.environ, BL_LINK=str(shortcut)), encoding="utf-8")
            executable, location = json.loads(output)
            icon, _, index = location.rpartition(",")
            if index.strip() != "0" or not all(points_to_target(p, target) for p in (executable, icon)):
                raise RuntimeError(f"{shortcut}: expected {target} and its first icon, "
                                   f"got target {executable!r} and icon {location!r}")


def verify(root, package, programs):
    def run(name, *args):
        binary = root / "bin" / (name + EXE)
        result = subprocess.run([binary, *args], cwd=root, stdout=subprocess.PIPE, text=True, timeout=120)
        if WINDOWS and result.returncode == 0xC0000135:
            print("Available DLLs:", [path.name for path in (root / "lib").glob("*.dll")])
            if shutil.which("llvm-readobj"):
                imports = subprocess.check_output(["llvm-readobj", "--coff-imports", binary], text=True)
                print("Imported DLLs:", re.findall(r"Name: (.*)", imports))
        result.check_returncode()
        return result.stdout

    companions = [path for language in LANGUAGES for path in language_files(language) if (root / path).exists()]
    if companions:
        raise RuntimeError(f"Script languages are opt-in but {package} includes {companions}")
    installed = {str(path.relative_to(root)) for path in root.glob("languages/*/lib*/*")}
    expected = {f"languages/{language}/{path}" for language in LANGUAGES for path in language_files(language)
                if package == "sdk-layout"}
    if installed != expected:
        raise RuntimeError(f"Unexpected script languages in {package}: {sorted(installed ^ expected)}")
    if not (root / "README.md").is_file() or any((root / f).exists() for f in ("COPYING.txt", "LICENSE")):
        raise RuntimeError("Unexpected documentation or license layout")
    if WINDOWS and programs:
        for item in ("LICENSES/curl-COPYING.txt", "LICENSES/WARDROBE-LICENSE.txt", "lib/libcurl-x64.dll"):
            if not (root / item).is_file():
                raise RuntimeError(f"Missing {item}")
        for dll in root.rglob("*.dll"):
            if dll.parent != root / "lib":
                raise RuntimeError(f"Misplaced DLL {dll}")
    for program in programs:
        run(Path(program).name, "--help")
        if WINDOWS:
            filename = Path(program).name + EXE
            for folder in ("bin", "lib"):
                check_windows_subsystem(root / folder / filename, filename in WINDOWED)
            if windows_icon(root / "bin" / filename) != windows_icon(root / "lib" / filename):
                raise RuntimeError(f"Launcher and program icons differ for {filename}")
    if package in ("sdk", "sdk-layout"):
        for item in ("include/bluelava/module.h", "import/bluelava/core/package.d",
                     "lib/bluelava/core/" + ("bluelava_core.lib" if WINDOWS else "libbluelava_core.a")):
            if not (root / item).is_file():
                raise RuntimeError(f"Missing SDK file {item}")
    if PLAYER[1] in programs:
        run("bluelava-player-headless", "--frames", "2")
    if WINDOWS and PLAYER[0] in programs:
        targets = {"Blue Lava Player": root / "bin/bluelava-player.exe"}
        if "designer/bluelava-designer" in programs:
            targets["Blue Lava Designer"] = root / "bin/bluelava-designer.exe"
        check_windows_install(root, targets)
    if not WINDOWS and (PLAYER[0] in programs or ADMIN[0] in programs):
        check_linux_install(root, programs)
    if CLI[0] in programs:
        if VERSION not in run("bluelavacli", "version"):
            raise ValueError("CLI and Bazel module versions differ")
        for tool in ("glslc", "spirv-val"):
            run(tool, "--version")
    if package == "sdk-layout":
        if WINDOWS:
            for dll in ("wardrobe_c.dll", "shaderc.dll", "SPIRV-Tools.dll", "SPIRV-Tools-opt.dll"):
                if not (root / "lib" / dll).is_file():
                    raise RuntimeError(f"Missing {dll}")
        else:
            for component in ("Player", "Designer", "Admin"):
                check_desktop(root / "share", component, "bluelava-" + component.lower())
        for example in ("classic-chess", "platformer", "causal-horizon"):
            run("bluelavacli", "validate", "examples/" + example)
        game = root / "examples/causal-horizon"
        if LANGUAGES:
            shutil.rmtree(root / "languages/javascript")
            missing = subprocess.run([root / "bin/bluelavacli", "build", game], cwd=root,
                                     stderr=subprocess.PIPE, text=True, timeout=120)
            if missing.returncode != 1 or "bluelava-javascript-linux-x86_64" not in missing.stderr:
                raise RuntimeError(f"Expected a missing JavaScript package diagnostic: {missing.stderr}")
            shutil.unpack_archive(DIST / f"bluelava-javascript-{PLATFORM}.tar.gz", root)
        run("bluelavacli", "build", game)
        if LANGUAGES:
            bundled = {path for language in LANGUAGES for path in language_files(language)
                       if (game / "bundle" / path).exists()}
            if bundled != set(language_files("javascript")):
                raise RuntimeError(f"Unexpected script languages in the game bundle: {sorted(bundled)}")
        if WINDOWS:
            if windows_icon(game / "bundle/causal-horizon.exe") == windows_icon(root / "lib/bluelava-player.exe"):
                raise RuntimeError("The game did not replace the default icon")
            run("bluelavacli", "package", game, "--no-build", "--format", "zip")
            with tempfile.TemporaryDirectory() as work:
                shutil.unpack_archive(next((game / "dist").glob("*.zip")), work)
                folder = next(Path(work).iterdir())
                check_windows_install(folder, {"causal-horizon": folder / "causal-horizon.exe"})
        else:
            check_desktop(game / "bundle/share", "Game.causal-horizon", "causal-horizon")
            if shutil.which("dpkg-deb"):
                config = game / "project.json"
                settings = json.loads(config.read_text())
                settings["packaging"] = {"maintainer": "Release Check <test@example.com>"}
                config.write_text(json.dumps(settings))
                run("bluelavacli", "package", game, "--no-build", "--format", "deb")
                with tempfile.TemporaryDirectory() as work:
                    deb = next((game / "dist").glob("*.deb"))
                    subprocess.run(["dpkg-deb", "-x", deb, work], check=True)
                    check_desktop(Path(work) / "usr/share", "Game.causal-horizon", "/usr/bin/causal-horizon")
                    if (Path(work) / "opt/causal-horizon/install.sh").exists():
                        raise RuntimeError("Debian packages should not include the portable installer")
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
        if WINDOWS:
            if windows_icon(headless / "bundle/headless.exe") != windows_icon(root / "lib/bluelava-player-headless.exe"):
                raise RuntimeError("Missing fallback Player icon")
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
        check_windows_subsystem(bundle / (name + EXE), name != "headless")
        if b">PerMonitorV2</dpiAwareness>" not in (bundle / (name + EXE)).read_bytes():
            raise RuntimeError(f"{name} does not declare per-monitor DPI awareness")
        for notice in ("curl-COPYING.txt", "WARDROBE-LICENSE.txt"):
            if not (bundle / "licenses" / notice).is_file():
                raise RuntimeError(f"Missing game license {notice}")
        beside = {path.name.lower() for path in bundle.glob("*.dll")}
        if "vcruntime140.dll" not in beside or any(not dll.startswith(("vcruntime140", "msvcp140", "concrt140"))
                                                   for dll in beside):
            raise RuntimeError(f"Expected only the Visual C++ runtime beside the game: {sorted(beside)}")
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
    for language in LANGUAGES:
        package_language(language)
    for package, programs in PACKAGES.items():
        name = f"blue-lava-{PLATFORM}" if package == "sdk-layout" else f"bluelava-{package}-{PLATFORM}"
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
