// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.cooking.packaging;

import bluelava.cooking.cooker : desktopInstaller, removeGeneratedDirectory;
import bluelava.cooking.desktop : squareIcons;
import bluelava.cooking.project_model;
import bluelava.core.manifest : GameManifest, ContentPackageKind;
import bluelava.core.module_descriptors : BlueLavaEngineVersion, ModuleVersion;
import bluelava.wardrobe.native : WARDROBE_READ_WRITE;
import bluelava.wardrobe.resource : WardrobeResourceProvider;
import std.algorithm.iteration : map;
import std.algorithm.searching : all, any, canFind, endsWith, startsWith;
import std.algorithm.sorting : sort;
import std.array : array, join, replace, split;
import std.ascii : isAlphaNum, isDigit, isHexDigit, isLower;
import std.conv : ConvException, octal, to;
import std.file : copy, dirEntries, exists, getSize, isDir, isFile, isSymlink, mkdirRecurse, read, readText,
    rename, setAttributes, SpanMode, write;
import std.json : JSONOptions, JSONType, JSONValue, parseJSON;
import std.path : absolutePath, baseName, buildNormalizedPath, buildPath, dirName, dirSeparator, extension,
    pathSeparator, relativePath;
import std.process : environment, spawnProcess, wait;
import std.stdio : stdout, writeln;
import std.string : indexOf, lineSplitter, strip, toLower;
import std.uuid : randomUUID;

version (Posix)
{
    import std.file : getAttributes, readLink, symlink;
}

enum PackagePlatform
{
    linux,
    windows,
}

enum PackageFormat
{
    deb,
    rpm,
    tarGz,
    tarXz,
    appImage,
    msix,
    msi,
    exe,
    zip,
}

/// One distributable format and the tools that can produce it. Any one tool set is enough.
struct PackageFormatInfo
{
    PackageFormat format;
    /// Name used in `project.json` and by `bluelavacli package --format`.
    string identifier;
    string label;
    PackagePlatform platform;
    string[][] toolSets;
}

immutable PackageFormatInfo[] packageFormats = [
    {PackageFormat.deb, "deb", "Debian package (.deb)", PackagePlatform.linux, [["dpkg-deb"], ["nfpm"]]},
    {PackageFormat.rpm, "rpm", "RPM for Red Hat and Fedora (.rpm)", PackagePlatform.linux, [["rpmbuild"], ["nfpm"]]},
    {PackageFormat.tarGz, "tar.gz", "Tarball (.tar.gz, faster)", PackagePlatform.linux, [["tar", "gzip"]]},
    {PackageFormat.tarXz, "tar.xz", "Tarball (.tar.xz, smaller)", PackagePlatform.linux, [["tar", "xz"]]},
    {PackageFormat.appImage, "appimage", "AppImage (.AppImage)", PackagePlatform.linux, [["appimagetool"]]},
    {PackageFormat.msix, "msix", "Microsoft Store (.msix)", PackagePlatform.windows, [["makeappx"]]},
    {PackageFormat.msi, "msi", "MSI installer (.msi)", PackagePlatform.windows, [["wix"]]},
    {PackageFormat.exe, "exe", "Setup program (.exe)", PackagePlatform.windows, [["iscc"], ["makensis"]]},
    {PackageFormat.zip, "zip", "Portable zip (.zip)", PackagePlatform.windows, []},
];

/// One value a package needs beyond the project's own details.
struct PackageField
{
    string key;
    string label;
    string placeholder;
    PackageFormat[] formats;
}

immutable PackageField[] packageFields = [
    {"packageName", "Package ID", "Lowercase letters, digits and hyphens", [PackageFormat.deb, PackageFormat.rpm,
        PackageFormat.tarGz, PackageFormat.tarXz, PackageFormat.appImage, PackageFormat.msix, PackageFormat.msi,
        PackageFormat.exe, PackageFormat.zip]},
    {"summary", "Summary", "One line about the game", [PackageFormat.deb, PackageFormat.rpm]},
    {"maintainer", "Maintainer", "Name <email@example.com>", [PackageFormat.deb, PackageFormat.rpm]},
    {"section", "Section", "games", [PackageFormat.deb, PackageFormat.rpm]},
    {"debianDependencies", "Debian needs", "Optional, such as libvulkan1", [PackageFormat.deb]},
    {"rpmDependencies", "RPM needs", "Optional, such as vulkan-loader", [PackageFormat.rpm]},
    {"rpmRelease", "RPM release", "1", [PackageFormat.rpm]},
    {"license", "License", "SPDX license expression", [PackageFormat.rpm]},
    {"identityName", "Identity name", "Partner Center: Package/Identity/Name", [PackageFormat.msix]},
    {"publisher", "Publisher", "Partner Center: CN=...", [PackageFormat.msix]},
    {"publisherDisplayName", "Publisher name", "Partner Center: PublisherDisplayName", [PackageFormat.msix]},
    {"assets", "Logo", "An image, or a folder of Store logo PNGs", [PackageFormat.msix]},
    {"productName", "Product name", "Name shown by Windows", [PackageFormat.msi, PackageFormat.exe]},
    {"manufacturer", "Manufacturer", "Company or author", [PackageFormat.msi, PackageFormat.exe]},
    {"upgradeCode", "Upgrade code", "GUID that stays the same for every version", [PackageFormat.msi, PackageFormat.exe]},
];

/// The logos `AppxManifest.xml` names.
immutable string[] msixLogos = ["StoreLogo.png", "Square150x150Logo.png", "Square44x44Logo.png"];

/// The width and height of each logo in `msixLogos` when it is made from one image.
immutable uint[] msixLogoSizes = [50, 150, 44];

enum defaultPackageDirectory = "dist";

/// The `packaging` object of `project.json`.
struct PackagingSettings
{
    string[] formats;
    /// Never saved: a remembered `false` would package an old game under a new version.
    bool rebuild = true;
    string outputDirectory;
    /// Values by `PackageField.key`. A missing one uses `packageFieldDefault`.
    string[string] fields;
    bool headless;
    bool force;
    bool includeReadme;
    string[] includePackages;
    string[] excludePackages;
}

/// What packaging reads from the project and its game manifest.
struct PackageProject
{
    string projectRoot;
    string bundleDirectory;
    string executableName;
    string identifier;
    string title;
    string versionText;
    string description;
    string author;
    string license;
    PackagingSettings settings;
    PackagingSettings[string] presets;
    string selectedPreset;
}

/// Resolve filters against manifest IDs, before replacing any bundle or installer.
string[] exportContent(const PackagingSettings settings, const GameManifest[] manifests)
{
    import std.exception : enforce;
    string[] selected;
    foreach (id; settings.includePackages ~ settings.excludePackages)
        enforce(manifests.canFind!(m => m.identifier == id), "Unknown content package " ~ id);
    foreach (ref manifest; manifests)
    {
        auto id = manifest.identifier;
        bool base = manifest.packageKind == ContentPackageKind.game;
        bool excluded = settings.excludePackages.canFind(id);
        enforce(!excluded || !base, "Cannot exclude the base game " ~ id);
        enforce(!excluded || !settings.includePackages.canFind(id), "Conflicting filters for " ~ id);
        if (!excluded && (base || !settings.includePackages.length || settings.includePackages.canFind(id)))
            selected ~= id;
    }
    enforce(selected.length, "No game content selected.");
    foreach (ref manifest; manifests)
        if (selected.canFind(manifest.identifier))
            foreach (ref dependency; manifest.packageDependencies)
                enforce(!dependency.required || selected.canFind(dependency.identifier),
                    manifest.identifier ~ " requires missing package " ~ dependency.identifier);
    return selected;
}

bool validPresetName(string name)
{
    return name.length && name[0] != '-' && name.length <= 64 && name == name.strip &&
        name.all!(c => isAlphaNum(c) || c == '-' || c == '_' || c == ' ') &&
        name.toLower != "default";
}

/// Serialize only known export fields. Tool locations and signing credentials stay local.
JSONValue packageConfiguration(const PackageProject project)
{
    auto root = packagingSettingsJson(project.settings, project);
    if (project.presets.length)
    {
        auto presets = JSONValue.emptyOrderedObject;
        foreach (name; project.presets.keys.sort)
        {
            auto settings = project.presets[name];
            auto entry = packagingSettingsJson(settings, project);
            entry["headless"] = settings.headless;
            entry["force"] = settings.force;
            entry["includeReadme"] = settings.includeReadme;
            entry["include"] = JSONValue(settings.includePackages.dup);
            entry["exclude"] = JSONValue(settings.excludePackages.dup);
            presets[name] = entry;
        }
        root["presets"] = presets;
        if (project.selectedPreset.length) root["selectedPreset"] = project.selectedPreset;
    }
    return root;
}

private void readPresets(JSONValue config, ref PackageProject project, bool readme)
{
    import std.exception : enforce;
    auto block = "packaging" in config;
    if (block is null || block.type != JSONType.object) return;
    auto presets = "presets" in *block;
    if (presets is null) return;
    foreach (name, entry; presets.object)
    {
        enforce(validPresetName(name) && entry.type == JSONType.object, "Invalid export preset " ~ name);
        auto settings = parsePackagingSettings(JSONValue(["packaging": entry]));
        if (auto formats = "formats" in entry)
            enforce(formats.array.length == settings.formats.length, "Unknown format in " ~ name);
        if (auto value = "headless" in entry) settings.headless = value.boolean;
        if (auto value = "force" in entry) settings.force = value.boolean;
        settings.includeReadme = readme;
        if (auto value = "includeReadme" in entry) settings.includeReadme = value.boolean;
        if (auto values = "include" in entry)
            foreach (value; values.array) settings.includePackages ~= value.str;
        if (auto values = "exclude" in entry)
            foreach (value; values.array) settings.excludePackages ~= value.str;
        project.presets[name] = settings;
    }
    auto selected = jsonString(*block, "selectedPreset");
    if (selected in project.presets) project.selectedPreset = selected;
}

PackagePlatform hostPackagePlatform()
{
    version (Windows)
    {
        return PackagePlatform.windows;
    }
    else
    {
        return PackagePlatform.linux;
    }
}

bool findPackageFormat(string identifier, out PackageFormatInfo info)
{
    foreach (ref candidate; packageFormats)
    {
        if (candidate.identifier == identifier)
        {
            info = packageFormatInfo(candidate.format);
            return true;
        }
    }
    return false;
}

PackageFormatInfo packageFormatInfo(PackageFormat format)
{
    foreach (ref candidate; packageFormats)
    {
        if (candidate.format == format)
        {
            PackageFormatInfo info = {candidate.format, candidate.identifier, candidate.label, candidate.platform};
            foreach (tools; candidate.toolSets)
            {
                info.toolSets ~= tools.dup;
            }
            return info;
        }
    }
    assert(false, "every format is listed");
}

private string jsonString(const JSONValue root, string key)
{
    auto value = key in root;
    return value is null || value.type != JSONType.string ? null : value.str.strip;
}

PackagingSettings parsePackagingSettings(const JSONValue config)
{
    PackagingSettings settings;
    auto packaging = config.type == JSONType.object ? "packaging" in config : null;
    if (packaging is null || packaging.type != JSONType.object)
    {
        return settings;
    }
    if (auto formats = "formats" in *packaging)
    {
        if (formats.type == JSONType.array)
        {
            foreach (ref item; formats.array)
            {
                PackageFormatInfo info;
                if (item.type == JSONType.string && findPackageFormat(item.str, info))
                {
                    settings.formats ~= item.str;
                }
            }
        }
    }
    settings.outputDirectory = jsonString(*packaging, "output");
    foreach (ref field; packageFields)
    {
        string value = jsonString(*packaging, field.key);
        if (value.length != 0)
        {
            settings.fields[field.key] = value;
        }
    }
    return settings;
}

/// Leaves out values that match the project's defaults, so those keep following the project.
JSONValue packagingSettingsJson(const PackagingSettings settings, const PackageProject project)
{
    JSONValue root = JSONValue.emptyOrderedObject;
    root["formats"] = JSONValue(settings.formats.dup);
    if (settings.outputDirectory.length != 0)
    {
        root["output"] = JSONValue(settings.outputDirectory);
    }
    foreach (ref field; packageFields)
    {
        string value = settings.fields.get(field.key, "").strip;
        if (value.length != 0 && value != packageFieldDefault(project, field.key))
        {
            root[field.key] = JSONValue(value);
        }
    }
    return root;
}

/// Reads the project, its game manifest and its saved packaging settings.
bool loadPackageProject(string projectRoot, out PackageProject project, out string error)
{
    ProjectConfig config;
    if (!loadProjectConfig(projectRoot, config, error))
    {
        return false;
    }
    project.projectRoot = buildNormalizedPath(absolutePath(projectRoot));
    project.bundleDirectory = resolveProjectPath(project.projectRoot, config.bundleRoot);
    project.identifier = config.projectIdentifier;
    project.title = config.displayName;
    try
    {
        foreach (path; [buildPath(projectRoot, "project.json"), buildPath(projectRoot, "project", "project.json")])
        {
            if (exists(path) && isFile(path))
            {
                auto document = parseJSON(readText(path));
                project.settings = parsePackagingSettings(document);
                readPresets(document, project, config.includeReadme);
                break;
            }
        }
        string manifestPath = findPackageManifestFile(
            buildPath(resolveProjectPath(project.projectRoot, config.sourceRoot), "game"));
        if (manifestPath.length != 0)
        {
            JSONValue manifest = parseJSON(readText(manifestPath));
            if (manifest.type == JSONType.object)
            {
                string identifier = jsonString(manifest, "identifier");
                string title = jsonString(manifest, "title");
                project.identifier = identifier.length != 0 ? identifier : project.identifier;
                project.title = title.length != 0 ? title : project.title;
                project.versionText = jsonString(manifest, "version");
                project.description = jsonString(manifest, "description");
                project.author = jsonString(manifest, "author");
                project.license = jsonString(manifest, "license");
            }
        }
    }
    catch (Exception ex)
    {
        error = "unable to read the project's details: " ~ ex.msg;
        return false;
    }
    if (project.title.length == 0)
    {
        project.title = project.identifier;
    }
    project.executableName = config.executableName.length != 0 ? config.executableName : project.identifier;
    return true;
}

private string packageSlug(string text)
{
    string slug;
    foreach (char c; text.toLower)
    {
        if (isLower(c) || isDigit(c))
        {
            slug ~= c;
        }
        else if (slug.length != 0 && slug[$ - 1] != '-')
        {
            slug ~= '-';
        }
    }
    while (slug.endsWith("-"))
    {
        slug = slug[0 .. $ - 1];
    }
    return slug;
}

/// The value a field has until the project sets its own. Empty when only the author can know it.
string packageFieldDefault(const PackageProject project, string key)
{
    switch (key)
    {
        case "packageName":
            return packageSlug(project.identifier);
        case "summary":
        case "productName":
            return project.title;
        case "maintainer":
        case "publisherDisplayName":
        case "manufacturer":
            return project.author;
        case "section":
            return "games";
        case "rpmRelease":
            return "1";
        case "license":
            return project.license;
        default:
            return null;
    }
}

string packageFieldValue(const PackageProject project, string key)
{
    string value = project.settings.fields.get(key, "").strip;
    return value.length != 0 ? value : packageFieldDefault(project, key);
}

/// Reads a `major.minor.patch` version. Missing parts are zero.
bool parsePackageVersion(string text, out uint[3] parts)
{
    string[] pieces = text.strip.split(".");
    if (pieces.length == 0 || pieces.length > 3)
    {
        return false;
    }
    foreach (index, piece; pieces)
    {
        if (piece.length == 0 || !piece.all!isDigit)
        {
            return false;
        }
        try
        {
            parts[index] = piece.to!uint;
        }
        catch (ConvException)
        {
            return false;
        }
    }
    return true;
}

/// The project's version as the format writes it: four parts for MSIX, three for the rest.
string packageVersion(PackageFormat format, string text)
{
    uint[3] parts;
    if (!parsePackageVersion(text, parts))
    {
        return null;
    }
    string canonical = parts[].map!(part => part.to!string).join(".");
    return format == PackageFormat.msix ? canonical ~ ".0" : canonical;
}

private bool isGuid(string text)
{
    string[] groups = text.split("-");
    if (groups.length != 5)
    {
        return false;
    }
    foreach (index, length; [8, 4, 4, 4, 12])
    {
        if (groups[index].length != length || !groups[index].all!isHexDigit)
        {
            return false;
        }
    }
    return true;
}

private string upgradeCode(const PackageProject project)
{
    string code = packageFieldValue(project, "upgradeCode");
    return code.startsWith("{") && code.endsWith("}") ? code[1 .. $ - 1] : code;
}

/// The image or the folder of finished PNGs that the Store logos come from.
string packageLogoSource(const PackageProject project)
{
    string assets = packageFieldValue(project, "assets");
    return assets.length == 0 ? null : resolveProjectPath(project.projectRoot, assets);
}

private ubyte[][] storeLogos(string image)
{
    try
    {
        return squareIcons(cast(ubyte[]) read(image), msixLogoSizes);
    }
    catch (Exception)
    {
        return null;
    }
}

/// Fills the package's `Assets` folder from the project's image or folder of finished PNGs.
void stageStoreLogos(const PackageProject project, string assets)
{
    mkdirRecurse(assets);
    string source = packageLogoSource(project);
    if (isFile(source))
    {
        ubyte[][] logos = storeLogos(source);
        if (logos.length != msixLogos.length)
        {
            throw new Exception("unable to read the logo '" ~ source ~ "'.");
        }
        foreach (index, logo; msixLogos)
        {
            write(buildPath(assets, logo), logos[index]);
        }
        return;
    }
    foreach (entry; dirEntries(source, SpanMode.shallow))
    {
        if (entry.isFile && entry.name.extension.toLower == ".png")
        {
            copy(entry.name, buildPath(assets, baseName(entry.name)));
        }
    }
}

/// What stops the project from being packaged in the format, or null when nothing does.
string packageProblem(PackageFormat format, const PackageProject project)
{
    uint[3] parts;
    if (!parsePackageVersion(project.versionText, parts))
    {
        return "Version must be major.minor.patch, such as 1.0.0.";
    }
    foreach (ref field; packageFields)
    {
        if (!field.formats.canFind(format))
        {
            continue;
        }
        string value = packageFieldValue(project, field.key);
        if (value.length == 0 && field.key != "debianDependencies" && field.key != "rpmDependencies")
        {
            return "Enter " ~ field.label ~ " for " ~ packageFormatInfo(format).label ~ ".";
        }
        if (value.any!(c => c < ' '))
        {
            return field.label ~ " must be one line.";
        }
    }
    string name = packageFieldValue(project, "packageName");
    if (name.length < 2 || !isAlphaNum(name[0]) ||
        !name.all!(c => c < 128 && (isLower(c) || isDigit(c) || c == '-' || c == '+' || c == '.')))
    {
        return "Package ID needs two or more lowercase letters, digits, or . + - and starts with a letter or digit.";
    }
    switch (format)
    {
        case PackageFormat.deb:
        case PackageFormat.rpm:
            string maintainer = packageFieldValue(project, "maintainer");
            ptrdiff_t open = maintainer.indexOf('<');
            if (open <= 0 || !maintainer.endsWith(">") || maintainer[open .. $].indexOf('@') < 0)
            {
                return "Maintainer must look like Name <email@example.com>.";
            }
            if (format == PackageFormat.rpm &&
                !packageFieldValue(project, "rpmRelease").all!(c => c < 128 && (isAlphaNum(c) || c == '.')))
            {
                return "RPM release can hold letters, digits and dots.";
            }
            return null;
        case PackageFormat.msix:
            string identity = packageFieldValue(project, "identityName");
            if (identity.length < 3 || identity.length > 50 ||
                !identity.all!(c => c < 128 && (isAlphaNum(c) || c == '.' || c == '-')))
            {
                return "Identity name needs 3 to 50 letters, digits, dots or hyphens.";
            }
            if (!packageFieldValue(project, "publisher").startsWith("CN="))
            {
                return "Publisher must start with CN=, exactly as Partner Center shows it.";
            }
            if (parts[0] == 0)
            {
                return "The Microsoft Store needs version 1.0.0 or later.";
            }
            if (parts[].any!(part => part > 65_535))
            {
                return "Each version part must be 65535 or less for MSIX.";
            }
            string assets = packageLogoSource(project);
            if (!exists(assets))
            {
                return "The logo does not exist: " ~ assets;
            }
            if (isFile(assets))
            {
                return storeLogos(assets).length != 0 ? null
                    : "The logo must be a PNG, JPEG, WebP or BMP image: " ~ assets;
            }
            foreach (logo; msixLogos)
            {
                string path = buildPath(assets, logo);
                if (!exists(path) || !isFile(path))
                {
                    return "The logo folder needs " ~ logo ~ ": " ~ assets;
                }
            }
            return null;
        case PackageFormat.msi:
        case PackageFormat.exe:
            if (!isGuid(upgradeCode(project)))
            {
                return "Upgrade code must be a GUID.";
            }
            if (windowsFileName(packageFieldValue(project, "productName")).length == 0)
            {
                return "Product name needs a character that Windows allows in file names.";
            }
            if (format == PackageFormat.msi && (parts[0] > 255 || parts[1] > 255 || parts[2] > 65_535))
            {
                return "MSI versions go up to 255.255.65535.";
            }
            return null;
        default:
            return null;
    }
}

/// Finds a packaging tool in the given folders, then on `PATH`, then where its Windows installer puts it.
string findPackagingTool(string name, const string[] directories)
{
    string[] candidates = directories.dup ~ environment.get("PATH", "").split(pathSeparator);
    version (Windows)
    {
        name ~= ".exe";
        string programs = environment.get("ProgramFiles(x86)", "");
        if (programs.length != 0)
        {
            candidates ~= [buildPath(programs, "Inno Setup 6"), buildPath(programs, "NSIS")];
            string kits = buildPath(programs, "Windows Kits", "10", "bin");
            if (exists(kits) && isDir(kits))
            {
                string[] sdks = dirEntries(kits, "10.*", SpanMode.shallow).map!(entry => entry.name.idup).array;
                sdks.sort!((left, right) => left > right);
                foreach (sdk; sdks)
                {
                    candidates ~= buildPath(sdk, "x64");
                }
            }
        }
    }
    foreach (directory; candidates)
    {
        if (directory.strip.length == 0)
        {
            continue;
        }
        string path = buildPath(directory.strip, name);
        if (exists(path) && isFile(path) && isRunnable(path))
        {
            return absolutePath(path);
        }
    }
    return null;
}

private bool isRunnable(string path)
{
    version (Posix)
    {
        return (getAttributes(path) & octal!111) != 0;
    }
    else
    {
        return true;
    }
}

private string[] findToolSet(const PackageFormatInfo info, const string[] directories)
{
    foreach (tools; info.toolSets)
    {
        string[] paths = tools.map!(tool => findPackagingTool(tool, directories)).array;
        if (paths.all!(path => path.length != 0))
        {
            return paths;
        }
    }
    return null;
}

/// Why this computer cannot make the format, or null when it can.
string packageFormatUnavailable(PackageFormat format, const string[] toolDirectories,
    PackagePlatform host = hostPackagePlatform())
{
    PackageFormatInfo info = packageFormatInfo(format);
    if (info.platform != host)
    {
        return info.platform == PackagePlatform.windows ? "Needs Windows" : "Needs Linux";
    }
    if (info.toolSets.length == 0 || findToolSet(info, toolDirectories).length != 0)
    {
        return null;
    }
    return "Needs " ~ info.toolSets.map!(tools => tools.join(" and ")).join(" or ");
}

private enum debianArchitecture = architectureName("amd64", "arm64");
private enum linuxArchitecture = architectureName("x86_64", "aarch64");
private enum windowsArchitecture = architectureName("x64", "arm64");

private string architectureName(string x86, string arm)
{
    version (AArch64)
    {
        return arm;
    }
    else
    {
        return x86;
    }
}

/// The name of the finished package.
string packageFileName(PackageFormat format, const PackageProject project)
{
    string name = packageFieldValue(project, "packageName");
    string number = packageVersion(format, project.versionText);
    final switch (format)
    {
        case PackageFormat.deb:
            return name ~ "_" ~ number ~ "_" ~ debianArchitecture ~ ".deb";
        case PackageFormat.rpm:
            return name ~ "-" ~ number ~ "-" ~ packageFieldValue(project, "rpmRelease") ~ "." ~ linuxArchitecture ~
                ".rpm";
        case PackageFormat.tarGz:
            return name ~ "-" ~ number ~ "-linux-" ~ linuxArchitecture ~ ".tar.gz";
        case PackageFormat.tarXz:
            return name ~ "-" ~ number ~ "-linux-" ~ linuxArchitecture ~ ".tar.xz";
        case PackageFormat.appImage:
            return name ~ "-" ~ number ~ "-" ~ linuxArchitecture ~ ".AppImage";
        case PackageFormat.msix:
            return name ~ "_" ~ number ~ "_" ~ windowsArchitecture ~ ".msix";
        case PackageFormat.msi:
            return name ~ "-" ~ number ~ "-" ~ windowsArchitecture ~ ".msi";
        case PackageFormat.exe:
            return name ~ "-" ~ number ~ "-" ~ windowsArchitecture ~ "-setup.exe";
        case PackageFormat.zip:
            return name ~ "-" ~ number ~ "-windows-" ~ windowsArchitecture ~ ".zip";
    }
}

/// The game program's file name inside a bundle built on this computer.
string packageExecutable(const PackageProject project)
{
    version (Windows)
    {
        if (!project.executableName.toLower.endsWith(".exe"))
        {
            return project.executableName ~ ".exe";
        }
    }
    return project.executableName;
}

/// Packages the built bundle in each format and moves the results to `outputDirectory`. Tools write
/// their progress to standard output and error. Each format gets its own staging folder.
bool createPackages(const PackageProject project, const PackageFormat[] formats, string outputDirectory,
    const string[] toolDirectories, out string error)
{
    string bundle = buildNormalizedPath(absolutePath(project.bundleDirectory));
    string output = buildNormalizedPath(absolutePath(outputDirectory));
    string program = buildPath(bundle, packageExecutable(project));
    if (!exists(program) || !isFile(program))
    {
        error = "no built game at '" ~ program ~ "'. Build the project, or package with a rebuild.";
        return false;
    }
    if (output == bundle || output.startsWith(bundle ~ dirSeparator))
    {
        error = "the package folder '" ~ output ~ "' is inside the built game. Choose another folder.";
        return false;
    }
    foreach (format; formats)
    {
        PackageFormatInfo info = packageFormatInfo(format);
        string problem = packageFormatUnavailable(format, toolDirectories);
        if (problem.length == 0)
        {
            problem = packageProblem(format, project);
        }
        if (problem.length != 0)
        {
            error = info.label ~ ": " ~ problem;
            return false;
        }
        string work = buildPath(output, ".package-" ~ randomUUID().toString());
        scope (exit) removeStaging(work);
        try
        {
            mkdirRecurse(work);
            writeln("Packaging ", info.label);
            string artifact = buildPath(work, packageFileName(format, project));
            createPackage(format, project, bundle, work, artifact, findToolSet(info, toolDirectories));
            if (!exists(artifact))
            {
                throw new Exception("the packager did not write " ~ baseName(artifact) ~ ".");
            }
            string finished = buildPath(output, baseName(artifact));
            rename(artifact, finished);
            writeln("Packaged ", finished);
        }
        catch (Exception ex)
        {
            error = info.label ~ ": " ~ ex.msg;
            return false;
        }
    }
    return true;
}

private void removeStaging(string work)
{
    try
    {
        removeGeneratedDirectory(work);
    }
    catch (Exception ex)
    {
        writeln("warning: unable to remove '", work, "': ", ex.msg);
    }
}

private void createPackage(PackageFormat format, const PackageProject project, string bundle, string work,
    string artifact, const string[] tools)
{
    string name = packageFieldValue(project, "packageName");
    string program = packageExecutable(project);
    final switch (format)
    {
        case PackageFormat.deb:
        case PackageFormat.rpm:
            string root = buildPath(work, "root");
            stageLinuxRoot(project, bundle, root);
            if (baseName(tools[0]) == "nfpm")
            {
                string config = buildPath(work, "nfpm.yaml");
                write(config, nfpmConfiguration(format, project, root));
                runTool([tools[0], "package", "--config", config, "--packager",
                    format == PackageFormat.deb ? "deb" : "rpm", "--target", artifact]);
            }
            else if (format == PackageFormat.deb)
            {
                string control = buildPath(root, "DEBIAN");
                mkdirRecurse(control);
                write(buildPath(control, "control"), debianControl(project, installedKibibytes(root)));
                setMode(control, true);
                setMode(buildPath(control, "control"), false);
                runTool([tools[0], "--root-owner-group", "-Zxz", "--build", root, artifact]);
            }
            else
            {
                string spec = buildPath(work, "package.spec");
                write(spec, rpmSpec(project, root));
                runTool([tools[0], "-bb", "--target", linuxArchitecture,
                    "--define", "_topdir " ~ rpmText(buildPath(work, "rpmbuild")),
                    "--define", "_rpmdir " ~ rpmText(work),
                    "--define", "_rpmfilename " ~ rpmText(baseName(artifact)), spec]);
            }
            return;
        case PackageFormat.tarGz:
        case PackageFormat.tarXz:
            string folder = name ~ "-" ~ packageVersion(format, project.versionText);
            stageGame(bundle, buildPath(work, folder), true);
            runTool([tools[0], "--owner=0", "--group=0", "--numeric-owner", "--use-compress-program",
                tools[1], "-C", work, "-cf", artifact, folder]);
            return;
        case PackageFormat.appImage:
            string root = buildPath(work, "AppDir");
            stageGame(bundle, root);
            stageAppImage(root, program);
            runTool([tools[0], root, artifact],
                ["ARCH": linuxArchitecture, "APPIMAGE_EXTRACT_AND_RUN": "1"]);
            return;
        case PackageFormat.msix:
            string root = buildPath(work, "root");
            stageGame(bundle, root);
            stageStoreLogos(project, buildPath(root, "Assets"));
            write(buildPath(root, "AppxManifest.xml"), appxManifest(project, program));
            runTool([tools[0], "pack", "/o", "/d", root, "/p", artifact]);
            return;
        case PackageFormat.msi:
            string root = buildPath(work, "root");
            stageGame(bundle, root);
            string source = buildPath(work, "package.wxs");
            write(source, wixSource(project, root, program));
            runTool([tools[0], "build", source, "-arch", windowsArchitecture, "-o", artifact]);
            return;
        case PackageFormat.exe:
            string root = buildPath(work, "root");
            stageGame(bundle, root);
            enum byteOrderMark = "\uFEFF";
            if (baseName(tools[0]).toLower.startsWith("makensis"))
            {
                string script = buildPath(work, "setup.nsi");
                write(script, byteOrderMark ~ nsisScript(project, root, program, artifact));
                runTool([tools[0], script]);
            }
            else
            {
                string script = buildPath(work, "setup.iss");
                write(script, byteOrderMark ~ innoScript(project, root, program, artifact));
                runTool([tools[0], script]);
            }
            return;
        case PackageFormat.zip:
            string folder = name ~ "-" ~ packageVersion(format, project.versionText);
            stageGame(bundle, buildPath(work, folder), true);
            writeZip(buildPath(work, folder), folder, artifact);
            return;
    }
}

private void runTool(const string[] arguments, const string[string] variables = null)
{
    stdout.flush();
    int status = wait(spawnProcess(arguments, variables));
    if (status != 0)
    {
        throw new Exception(baseName(arguments[0]) ~ " failed with exit status " ~ status.to!string ~ ".");
    }
}

private void setMode(string path, bool executable)
{
    version (Posix)
    {
        setAttributes(path, executable ? octal!755 : octal!644);
    }
}

/// Copies the bundle. Folders and programs become 755 and other files 644, so a package does not
/// depend on the author's umask.
private void stageTree(string source, string destination, bool portable)
{
    mkdirRecurse(destination);
    setMode(destination, true);
    foreach (entry; dirEntries(source, SpanMode.breadth, false))
    {
        string relative = relativePath(entry.name, source);
        if (!portable && relative == desktopInstaller)
        {
            continue;
        }
        string target = buildPath(destination, relative);
        version (Posix)
        {
            if (entry.isSymlink)
            {
                symlink(readLink(entry.name), target);
                continue;
            }
        }
        if (entry.isDir)
        {
            mkdirRecurse(target);
            setMode(target, true);
            continue;
        }
        copy(entry.name, target);
        setMode(target, isRunnable(entry.name));
    }
}

/// Copies the bundle and stamps the copy's game, expansions and mods with this Blue Lava version.
private void stageGame(string bundle, string destination, bool portable = false)
{
    stageTree(bundle, destination, portable);
    string[] databases;
    foreach (folder; ["content", "mod"])
    {
        string packages = buildPath(destination, folder);
        if (!exists(packages))
        {
            continue;
        }
        foreach (entry; dirEntries(packages, ".catalog.drw", SpanMode.depth, false))
        {
            databases ~= dirName(entry.name);
        }
    }
    foreach (database; databases)
    {
        string error;
        auto provider = WardrobeResourceProvider.open(database, WARDROBE_READ_WRITE, error);
        if (provider is null)
        {
            throw new Exception("unable to open '" ~ database ~ "': " ~ error);
        }
        scope (exit) provider.destroy();
        if (!provider.stampPackagedWith(ModuleVersion(BlueLavaEngineVersion.major, BlueLavaEngineVersion.minor,
            BlueLavaEngineVersion.patch), error) || !provider.closeChecked(error))
        {
            throw new Exception("unable to stamp '" ~ database ~ "': " ~ error);
        }
        foreach (entry; dirEntries(database, SpanMode.depth, false))
        {
            setMode(entry.name, entry.isDir);
        }
    }
}

/// Stages the game in `/opt/<package>`, with its program linked from `/usr/bin` and its menu entry
/// and icon in `/usr/share`.
private void stageLinuxRoot(const PackageProject project, string bundle, string root)
{
    string name = packageFieldValue(project, "packageName");
    string program = packageExecutable(project);
    string game = buildPath(root, "opt", name);
    stageGame(bundle, game);
    setMode(buildPath(game, program), true);
    foreach (folder; ["applications", "icons"])
    {
        string source = buildPath(game, "share", folder);
        if (exists(source))
        {
            mkdirRecurse(buildPath(root, "usr", "share"));
            rename(source, buildPath(root, "usr", "share", folder));
        }
    }
    string share = buildPath(game, "share");
    if (exists(share) && dirEntries(share, SpanMode.shallow).empty)
    {
        removeGeneratedDirectory(share);
    }
    mkdirRecurse(buildPath(root, "usr", "bin"));
    version (Posix)
    {
        symlink("/opt/" ~ name ~ "/" ~ program, buildPath(root, "usr", "bin", program));
        // Launch the package's own program even if PATH contains another copy.
        string apps = buildPath(root, "usr", "share", "applications");
        if (exists(apps) && !isSymlink(apps))
        {
            foreach (entry; dirEntries(apps, "*.desktop", SpanMode.shallow, false))
            {
                if (!entry.isSymlink && entry.isFile)
                {
                    write(entry.name, readText(entry.name).replace("\nExec=\"", "\nExec=\"/usr/bin/"));
                }
            }
        }
    }
    setMode(root, true);
    foreach (entry; dirEntries(root, SpanMode.breadth, false))
    {
        if (!entry.isSymlink && entry.isDir)
        {
            setMode(entry.name, true);
        }
    }
}

/// An AppDir needs its menu entry and icon at the top and starts through `AppRun`.
private void stageAppImage(string root, string program)
{
    string applications = buildPath(root, "share", "applications");
    if (!exists(applications) || !exists(buildPath(root, "share", "icons")))
    {
        throw new Exception("an AppImage needs a windowed Player and a bundled icon. " ~
            "Check the game icon and turn off Headless Player, then rebuild.");
    }
    string[] launchers;
    foreach (entry; dirEntries(applications, "*.desktop", SpanMode.shallow))
    {
        launchers ~= entry.name;
    }
    foreach (entry; dirEntries(buildPath(root, "share", "icons"), "*.png", SpanMode.depth))
    {
        launchers ~= entry.name;
    }
    foreach (source; launchers)
    {
        string target = buildPath(root, baseName(source));
        copy(source, target);
        setMode(target, false);
    }
    version (Posix)
    {
        symlink(program, buildPath(root, "AppRun"));
    }
}

private ulong installedKibibytes(string root)
{
    ulong total;
    foreach (entry; dirEntries(root, SpanMode.breadth, false))
    {
        total += !entry.isSymlink && entry.isFile ? (entry.size + 1023) / 1024 : 1;
    }
    return total;
}

private string[] descriptionLines(const PackageProject project)
{
    string text = project.description.length != 0 ? project.description : project.title;
    return text.strip.lineSplitter.map!(line => line.strip.idup).array;
}

string debianControl(const PackageProject project, ulong installedSize)
{
    string control = "Package: " ~ packageFieldValue(project, "packageName") ~
        "\nVersion: " ~ packageVersion(PackageFormat.deb, project.versionText) ~
        "\nSection: " ~ packageFieldValue(project, "section") ~
        "\nPriority: optional" ~
        "\nArchitecture: " ~ debianArchitecture ~
        "\nMaintainer: " ~ packageFieldValue(project, "maintainer") ~
        "\nInstalled-Size: " ~ installedSize.to!string ~ "\n";
    string dependencies = packageFieldValue(project, "debianDependencies");
    if (dependencies.length != 0)
    {
        control ~= "Depends: " ~ dependencies ~ "\n";
    }
    control ~= "Description: " ~ packageFieldValue(project, "summary") ~ "\n";
    foreach (line; descriptionLines(project))
    {
        control ~= line.length == 0 ? " .\n" : " " ~ line ~ "\n";
    }
    return control;
}

/// `%` starts a macro in an RPM spec.
private string rpmText(string text)
{
    return text.replace("%", "%%");
}

string rpmSpec(const PackageProject project, string root)
{
    string name = packageFieldValue(project, "packageName");
    // The bundle carries its own libraries, so RPM must not strip them or derive dependencies from them.
    string spec = "%global debug_package %{nil}\n%global __os_install_post %{nil}\n%global _build_id_links none\n" ~
        "Name: " ~ name ~
        "\nVersion: " ~ packageVersion(PackageFormat.rpm, project.versionText) ~
        "\nRelease: " ~ packageFieldValue(project, "rpmRelease") ~
        "\nSummary: " ~ rpmText(packageFieldValue(project, "summary")) ~
        "\nLicense: " ~ rpmText(packageFieldValue(project, "license")) ~
        "\nGroup: " ~ rpmText(packageFieldValue(project, "section")) ~
        "\nPackager: " ~ rpmText(packageFieldValue(project, "maintainer")) ~
        "\nAutoReqProv: no\n";
    string dependencies = packageFieldValue(project, "rpmDependencies");
    if (dependencies.length != 0)
    {
        spec ~= "Requires: " ~ rpmText(dependencies) ~ "\n";
    }
    spec ~= "\n%description\n";
    foreach (line; descriptionLines(project))
    {
        spec ~= rpmText(line) ~ "\n";
    }
    spec ~= "\n%install\nmkdir -p \"%{buildroot}\"\ncp -a '" ~ rpmText(root.replace("'", "'\\''")) ~
        "/.' \"%{buildroot}/\"\n\n%files\n%defattr(-,root,root,-)\n\"/opt/" ~ name ~ "\"\n\"/usr/bin/" ~
        rpmText(packageExecutable(project)) ~ "\"\n";
    foreach (path; sharedFiles(root))
    {
        spec ~= "\"" ~ rpmText(path) ~ "\"\n";
    }
    return spec;
}

/// The menu entry and icon files, as absolute installed paths.
private string[] sharedFiles(string root)
{
    string[] paths;
    string share = buildPath(root, "usr", "share");
    if (exists(share))
    {
        foreach (entry; dirEntries(share, SpanMode.breadth, false))
        {
            if (entry.isFile)
            {
                paths ~= "/" ~ relativePath(entry.name, root);
            }
        }
    }
    return paths;
}

/// nfpm reads YAML, and JSON is YAML.
string nfpmConfiguration(PackageFormat format, const PackageProject project, string root)
{
    string name = packageFieldValue(project, "packageName");
    string program = packageExecutable(project);
    string dependencies = packageFieldValue(project,
        format == PackageFormat.deb ? "debianDependencies" : "rpmDependencies");
    JSONValue config = JSONValue([
        "name": name,
        "arch": debianArchitecture,
        "platform": "linux",
        "version": packageVersion(format, project.versionText),
        "section": packageFieldValue(project, "section"),
        "priority": "optional",
        "maintainer": packageFieldValue(project, "maintainer"),
        "description": (format == PackageFormat.deb ? packageFieldValue(project, "summary") ~ "\n" : "") ~
            descriptionLines(project).join("\n"),
    ]);
    if (format == PackageFormat.rpm)
    {
        config["release"] = JSONValue(packageFieldValue(project, "rpmRelease"));
        config["license"] = JSONValue(packageFieldValue(project, "license"));
        config["rpm"] = JSONValue(["summary": packageFieldValue(project, "summary"),
            "group": packageFieldValue(project, "section")]);
    }
    if (dependencies.length != 0)
    {
        config["depends"] = JSONValue(dependencies.split(",").map!(item => item.strip).array);
    }
    JSONValue[] contents = [
        JSONValue(["src": buildPath(root, "opt", name), "dst": "/opt/" ~ name, "type": "tree"]),
        JSONValue(["src": "/opt/" ~ name ~ "/" ~ program, "dst": "/usr/bin/" ~ program, "type": "symlink"]),
    ];
    foreach (path; sharedFiles(root))
    {
        contents ~= JSONValue(["src": root ~ path, "dst": path]);
    }
    config["contents"] = JSONValue(contents);
    return config.toPrettyString(JSONOptions.doNotEscapeSlashes) ~ "\n";
}

private string xmlText(string text)
{
    return text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;");
}

string appxManifest(const PackageProject project, string program)
{
    string description = descriptionLines(project).join(" ");
    return "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n" ~
        "<Package xmlns=\"http://schemas.microsoft.com/appx/manifest/foundation/windows10\"\n" ~
        "    xmlns:uap=\"http://schemas.microsoft.com/appx/manifest/uap/windows10\"\n" ~
        "    xmlns:rescap=\"http://schemas.microsoft.com/appx/manifest/foundation/windows10/restrictedcapabilities\"\n" ~
        "    IgnorableNamespaces=\"uap rescap\">\n" ~
        "  <Identity Name=\"" ~ xmlText(packageFieldValue(project, "identityName")) ~ "\" Publisher=\"" ~
        xmlText(packageFieldValue(project, "publisher")) ~ "\" Version=\"" ~
        packageVersion(PackageFormat.msix, project.versionText) ~ "\" ProcessorArchitecture=\"" ~
        windowsArchitecture ~ "\"/>\n" ~
        "  <Properties>\n    <DisplayName>" ~ xmlText(project.title) ~ "</DisplayName>\n" ~
        "    <PublisherDisplayName>" ~ xmlText(packageFieldValue(project, "publisherDisplayName")) ~
        "</PublisherDisplayName>\n    <Logo>Assets\\StoreLogo.png</Logo>\n  </Properties>\n" ~
        "  <Dependencies>\n    <TargetDeviceFamily Name=\"Windows.Desktop\" MinVersion=\"10.0.17763.0\" " ~
        "MaxVersionTested=\"10.0.22621.0\"/>\n  </Dependencies>\n" ~
        "  <Resources>\n    <Resource Language=\"en-us\"/>\n  </Resources>\n" ~
        "  <Applications>\n    <Application Id=\"Game\" Executable=\"" ~ xmlText(program) ~
        "\" EntryPoint=\"Windows.FullTrustApplication\">\n      <uap:VisualElements DisplayName=\"" ~
        xmlText(project.title) ~ "\" Description=\"" ~ xmlText(description) ~
        "\" BackgroundColor=\"transparent\" Square150x150Logo=\"Assets\\Square150x150Logo.png\" " ~
        "Square44x44Logo=\"Assets\\Square44x44Logo.png\"/>\n    </Application>\n  </Applications>\n" ~
        "  <Capabilities>\n    <rescap:Capability Name=\"runFullTrust\"/>\n  </Capabilities>\n</Package>\n";
}

/// Removes characters that Windows does not allow in file names.
private string windowsFileName(string text)
{
    string name;
    foreach (dchar c; text)
    {
        if (c >= ' ' && `<>:"/\|?*`.indexOf(c) < 0)
        {
            name ~= c;
        }
    }
    name = name.strip;
    while (name.endsWith("."))
    {
        name = name[0 .. $ - 1].strip;
    }
    return name;
}

/// `$(` starts a WiX preprocessor variable.
private string wixText(string text)
{
    return xmlText(text).replace("$(", "$$(");
}

string wixSource(const PackageProject project, string root, string program)
{
    string product = packageFieldValue(project, "productName");
    string folder = windowsFileName(product);
    size_t count;
    string references;

    string directory(string path, string indent)
    {
        string text;
        string[] entries = dirEntries(path, SpanMode.shallow).map!(entry => entry.name.idup).array;
        entries.sort();
        foreach (entry; entries)
        {
            string id = (++count).to!string;
            if (isDir(entry))
            {
                text ~= indent ~ "<Directory Id=\"d" ~ id ~ "\" Name=\"" ~ wixText(baseName(entry)) ~ "\">\n" ~
                    directory(entry, indent ~ "  ") ~ indent ~ "</Directory>\n";
                continue;
            }
            references ~= "      <ComponentRef Id=\"c" ~ id ~ "\"/>\n";
            text ~= indent ~ "<Component Id=\"c" ~ id ~ "\"><File Id=\"f" ~ id ~ "\" Source=\"" ~ wixText(entry) ~
                "\" KeyPath=\"yes\"";
            if (path == root && baseName(entry) == program)
            {
                text ~= "><Shortcut Id=\"StartMenu\" Directory=\"ProgramMenuFolder\" Name=\"" ~ wixText(folder) ~
                    "\" WorkingDirectory=\"INSTALLFOLDER\" Advertise=\"yes\"/></File>";
            }
            else
            {
                text ~= "/>";
            }
            text ~= "</Component>\n";
        }
        return text;
    }

    string files = directory(root, "        ");
    return "<Wix xmlns=\"http://wixtoolset.org/schemas/v4/wxs\">\n  <Package Name=\"" ~ wixText(product) ~
        "\" Manufacturer=\"" ~ wixText(packageFieldValue(project, "manufacturer")) ~ "\" Version=\"" ~
        packageVersion(PackageFormat.msi, project.versionText) ~ "\" UpgradeCode=\"" ~ upgradeCode(project) ~
        "\" Scope=\"perMachine\">\n" ~
        "    <MajorUpgrade DowngradeErrorMessage=\"A newer version is already installed.\"/>\n" ~
        "    <MediaTemplate EmbedCab=\"yes\"/>\n    <StandardDirectory Id=\"ProgramMenuFolder\"/>\n" ~
        "    <StandardDirectory Id=\"ProgramFiles6432Folder\">\n      <Directory Id=\"INSTALLFOLDER\" Name=\"" ~
        wixText(folder) ~ "\">\n" ~ files ~ "      </Directory>\n    </StandardDirectory>\n" ~
        "    <Feature Id=\"Game\">\n" ~ references ~ "    </Feature>\n  </Package>\n</Wix>\n";
}

string innoScript(const PackageProject project, string root, string program, string artifact)
{
    // A brace starts a constant, and a quote ends a parameter.
    static string value(string text)
    {
        return text.replace("{", "{{");
    }
    static string quoted(string text)
    {
        return "\"" ~ text.replace("\"", "\"\"") ~ "\"";
    }
    string product = packageFieldValue(project, "productName");
    string folder = windowsFileName(product);
    // Every file is listed because Inno Setup leaves hidden files out of a wildcard.
    string files;
    foreach (entry; dirEntries(root, SpanMode.breadth))
    {
        if (entry.isFile)
        {
            string folderName = dirName(relativePath(entry.name, root)).replace("/", "\\");
            files ~= "Source: " ~ quoted(entry.name) ~ "; DestDir: " ~
                quoted("{app}" ~ (folderName == "." ? "" : "\\" ~ value(folderName))) ~ "; Flags: ignoreversion\n";
        }
    }
    string icon = "Name: " ~ quoted("{autoprograms}\\" ~ value(folder)) ~ "; Filename: " ~
        quoted("{app}\\" ~ value(program)) ~ "; WorkingDir: \"{app}\"\n";
    return "[Setup]\nAppId={{" ~ upgradeCode(project) ~ "}\nAppName=" ~ value(product) ~ "\nAppVersion=" ~
        packageVersion(PackageFormat.exe, project.versionText) ~ "\nAppPublisher=" ~
        value(packageFieldValue(project, "manufacturer")) ~ "\nDefaultDirName={autopf}\\" ~ value(folder) ~
        "\nDisableProgramGroupPage=yes\nArchitecturesAllowed=" ~ windowsArchitecture ~
        "compatible\nArchitecturesInstallIn64BitMode=" ~ windowsArchitecture ~ "compatible\nUninstallDisplayIcon={app}\\" ~
        value(program) ~ "\nSolidCompression=yes\nOutputDir=" ~ dirName(artifact) ~ "\nOutputBaseFilename=" ~
        baseName(artifact, ".exe") ~ "\n\n[Files]\n" ~ files ~ "\n[Icons]\n" ~ icon ~
        "\n[Run]\nFilename: " ~ quoted("{app}\\" ~ value(program)) ~ "; Description: " ~
        quoted("Play " ~ value(product)) ~ "; Flags: nowait postinstall skipifsilent\n";
}

string nsisScript(const PackageProject project, string root, string program, string artifact)
{
    static string value(string text)
    {
        return text.replace("$", "$$").replace("\"", "$\\\"");
    }
    static string quoted(string text)
    {
        return "\"" ~ text ~ "\"";
    }
    string product = value(packageFieldValue(project, "productName"));
    string folder = value(windowsFileName(packageFieldValue(project, "productName")));
    string number = packageVersion(PackageFormat.exe, project.versionText);
    string key = "\"Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\{" ~ upgradeCode(project) ~ "}\"";
    string install;
    string removal;
    string[] directories = [root];
    foreach (entry; dirEntries(root, SpanMode.breadth))
    {
        if (entry.isDir)
        {
            directories ~= entry.name;
        }
    }
    // The uninstaller removes only what the installer wrote, in case the folder holds anything else.
    foreach_reverse (directory; directories)
    {
        string target = "$INSTDIR";
        if (directory != root)
        {
            target ~= "\\" ~ value(relativePath(directory, root).replace("/", "\\"));
        }
        string added = "  SetOutPath " ~ quoted(target) ~ "\n";
        foreach (entry; dirEntries(directory, SpanMode.shallow))
        {
            if (entry.isFile)
            {
                added ~= "  File " ~ quoted(entry.name) ~ "\n";
                removal ~= "  Delete " ~ quoted(target ~ "\\" ~ value(baseName(entry.name))) ~ "\n";
            }
        }
        install ~= added;
        if (directory != root)
        {
            removal ~= "  RMDir " ~ quoted(target) ~ "\n";
        }
    }
    string shortcut = quoted("$SMPROGRAMS\\" ~ folder ~ ".lnk");
    return "Unicode true\n!include \"MUI2.nsh\"\nName " ~ quoted(product) ~ " " ~
        quoted(product.replace("&", "&&")) ~ "\nOutFile " ~ quoted(artifact) ~
        "\nInstallDir " ~ quoted("$PROGRAMFILES64\\" ~ folder) ~ "\nRequestExecutionLevel admin\n" ~
        "SetCompressor /SOLID lzma\n!insertmacro MUI_PAGE_DIRECTORY\n!insertmacro MUI_PAGE_INSTFILES\n" ~
        "!insertmacro MUI_UNPAGE_CONFIRM\n!insertmacro MUI_UNPAGE_INSTFILES\n!insertmacro MUI_LANGUAGE \"English\"\n\n" ~
        "Section\n  SetShellVarContext all\n  SetRegView 64\n" ~ install ~
        "  WriteUninstaller \"$INSTDIR\\uninstall.exe\"\n  CreateShortcut " ~ shortcut ~ " " ~
        quoted("$INSTDIR\\" ~ value(program)) ~ "\n  WriteRegStr HKLM " ~ key ~ " \"DisplayName\" " ~ quoted(product) ~
        "\n  WriteRegStr HKLM " ~ key ~ " \"DisplayVersion\" " ~ quoted(number) ~
        "\n  WriteRegStr HKLM " ~ key ~ " \"Publisher\" " ~
        quoted(value(packageFieldValue(project, "manufacturer"))) ~
        "\n  WriteRegStr HKLM " ~ key ~ " \"UninstallString\" '\"$INSTDIR\\uninstall.exe\"'\nSectionEnd\n\n" ~
        "Section \"Uninstall\"\n  SetShellVarContext all\n  SetRegView 64\n" ~ removal ~ "  Delete " ~ shortcut ~
        "\n  Delete \"$INSTDIR\\uninstall.exe\"\n  RMDir \"$INSTDIR\"\n  DeleteRegKey HKLM " ~ key ~ "\nSectionEnd\n";
}

package(bluelava.cooking) void writeZip(string bundle, string folder, string artifact)
{
    import std.datetime.systime : SysTime;
    import std.zip : ArchiveMember, CompressionMethod, ZipArchive;

    auto archive = new ZipArchive();
    foreach (entry; dirEntries(bundle, SpanMode.breadth))
    {
        if (!entry.isFile)
        {
            continue;
        }
        auto member = new ArchiveMember();
        member.name = folder ~ "/" ~ relativePath(entry.name, bundle).replace("\\", "/");
        member.expandedData = cast(ubyte[]) read(entry.name);
        member.compressionMethod = CompressionMethod.deflate;
        member.time = entry.timeLastModified;
        archive.addMember(member);
    }
    write(artifact, archive.build());
}
