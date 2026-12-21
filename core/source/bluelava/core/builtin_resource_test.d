// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.builtin_resource_test;

import bluelava.core.builtin_resource;
import bluelava.core.resource;
import bluelava.core.resource_cache;
import bluelava.sulfur.native;
import std.file : chdir, getcwd, mkdirRecurse, read, remove, rmdirRecurse, tempDir, timeLastModified, write;
import std.format : format;
import std.path : baseName, buildPath, dirName;

unittest
{
    assert(playerApplicationId(null) == "com.totalknowledge.BlueLava.Player");
    assert(playerApplicationId("classic-chess") == "com.totalknowledge.BlueLava.Game.classic-chess");
    assert(playerApplicationId("../game") == "com.totalknowledge.BlueLava.Game._2e_2e_2fgame");
    assert(playerApplicationId("a/b") != playerApplicationId("a_2fb"));
}

// The provider reads disk by design, so these tests use real temporary directories.
private string testDirectory(string label)
{
    static ulong sequence;
    string location = buildPath(tempDir(), format("bluelava-builtin-%s-%s", label, ++sequence));
    mkdirRecurse(location);
    return location;
}

private void writeResource(string root, string relative, string content)
{
    string path = buildPath(root, relative);
    mkdirRecurse(dirName(path));
    write(path, content);
}

private BuiltinResourceRoot directoryRoot(string directory)
{
    BuiltinResourceRoot root;
    root.directory = directory;
    return root;
}

// Identifiers are relative paths that stay inside the resource directory.
unittest
{
    assert(validBuiltinIdentifier("branding/icon.png"));
    assert(validBuiltinIdentifier("engine/fonts/default.ttf"));
    assert(!validBuiltinIdentifier(""));
    assert(!validBuiltinIdentifier("/etc/passwd"));
    assert(!validBuiltinIdentifier("../secret"));
    assert(!validBuiltinIdentifier("branding/../../secret"));
    assert(!validBuiltinIdentifier("branding//icon.png"));
    assert(!validBuiltinIdentifier("./branding/icon.png"));
    assert(!validBuiltinIdentifier("branding\\icon.png"));
    assert(!validBuiltinIdentifier("C:/icon.png"));
}

// The provider serves files below its root, reports metadata, and never changes them.
unittest
{
    string root = testDirectory("provider");
    scope (exit) rmdirRecurse(root);
    writeResource(root, "branding/icon.png", "icon-bytes");
    string outside = baseName(root) ~ "-outside.txt";
    writeResource(dirName(root), outside, "outside");
    scope (exit) remove(buildPath(dirName(root), outside));
    auto before = timeLastModified(buildPath(root, "branding/icon.png"));

    auto provider = new BuiltinResourceProvider(directoryRoot(root));
    assert(provider.exists(ResourceId("branding/icon.png")));
    assert(!provider.exists(ResourceId("branding")));
    assert(!provider.exists(ResourceId("branding/missing.png")));
    assert(!provider.exists(ResourceId("../" ~ outside)));
    assert(provider.retrieve(ResourceId("../" ~ outside)).bytes.length == 0);

    ResourceMetadata info = provider.metadata(ResourceId("branding/icon.png"));
    assert(info.mediaType == "image/png");
    assert(info.byteSize == "icon-bytes".length);
    assert(provider.metadata(ResourceId("missing")).mediaType.length == 0);

    OwnedResource owned = provider.retrieve(ResourceId("branding/icon.png"));
    assert(owned.bytes == cast(immutable(ubyte)[]) "icon-bytes");
    provider.release(ResourceId("branding/icon.png"));
    assert(provider.retrieve(ResourceId("missing.png")).bytes.length == 0);
    assert(provider.retrieve(ResourceId("/etc/hostname")).bytes.length == 0);

    assert(cast(string) read(buildPath(root, "branding/icon.png")) == "icon-bytes");
    assert(timeLastModified(buildPath(root, "branding/icon.png")) == before);

    provider.destroy();
    assert(!provider.exists(ResourceId("branding/icon.png")));
    assert(provider.retrieve(ResourceId("branding/icon.png")).bytes.length == 0);
}

// builtin:// identifiers resolve through the provider registry and the context's resource cache.
unittest
{
    string root = testDirectory("cache");
    scope (exit) rmdirRecurse(root);
    writeResource(root, "branding/icon.png", "png");

    auto registry = new ResourceProviderRegistry();
    assert(registry.add(builtinResourceProvider, new BuiltinResourceProvider(directoryRoot(root))));
    ResourceCache cache;
    assert(ResourceCache.create(registry, 0, cache) == SULFUR_STATUS_SUCCESS);
    scope (exit)
    {
        cast(void) cache.destroy();
        registry.destroy();
    }

    ResourceHandle icon;
    assert(cache.acquireBytes(builtinBrandingIcon, icon) == SULFUR_STATUS_SUCCESS);
    assert(icon.bytes() == cast(const(ubyte)[]) "png");
    icon.release();

    ResourceHandle missing;
    assert(cache.acquireBytes("builtin://branding/missing.png", missing) != SULFUR_STATUS_SUCCESS);
    assert(cache.acquireBytes("builtin://../outside.png", missing) != SULFUR_STATUS_SUCCESS);
}

// Development mode (no bundle marker): explicit option, environment, runfiles directory, runfiles
// manifest, executable runfiles. Install layouts without a marker are not used.
unittest
{
    string base = testDirectory("development");
    scope (exit) rmdirRecurse(base);
    string explicitRoot = buildPath(base, "explicit");
    string environmentRoot = buildPath(base, "environment");
    string runfiles = buildPath(base, "runfiles");
    string executable = buildPath(base, "bin", "bluelava-player");
    mkdirRecurse(explicitRoot);
    mkdirRecurse(environmentRoot);
    mkdirRecurse(buildPath(runfiles, "_main", "resources"));
    mkdirRecurse(buildPath(base, "share", "bluelava", "resources"));
    mkdirRecurse(buildPath(base, "bin", "resources"));

    BuiltinResourceSearch search;
    search.explicitRoot = explicitRoot;
    search.environmentRoot = environmentRoot;
    search.runfilesDirectory = runfiles;
    search.executablePath = executable;
    BuiltinResourceRoot found;

    assert(findBuiltinResourceRoot(search, found) == BuiltinResourceRootStatus.found);
    assert(found.mode == BuiltinResourceMode.development);
    assert(found.directory == explicitRoot);

    search.explicitRoot = null;
    assert(findBuiltinResourceRoot(search, found) == BuiltinResourceRootStatus.found);
    assert(found.directory == environmentRoot);

    search.environmentRoot = null;
    assert(findBuiltinResourceRoot(search, found) == BuiltinResourceRootStatus.found);
    assert(found.directory == buildPath(runfiles, "_main", "resources"));

    search.runfilesDirectory = null;
    assert(findBuiltinResourceRoot(search, found) == BuiltinResourceRootStatus.notFound);
    assert(found.mode == BuiltinResourceMode.development);
    assert(!found.isFound());

    write(buildPath(base, "share", "bluelava", "VERSION"), "0.26.1219");
    assert(findBuiltinResourceRoot(search, found) == BuiltinResourceRootStatus.found);
    assert(found.mode == BuiltinResourceMode.development);
    assert(found.directory == buildPath(base, "share", "bluelava", "resources"));

    mkdirRecurse(buildPath(executable ~ ".runfiles", "_main", "resources"));
    assert(findBuiltinResourceRoot(search, found) == BuiltinResourceRootStatus.found);
    assert(found.directory == buildPath(executable ~ ".runfiles", "_main", "resources"));
}

// Bundled mode: a marker at share/bluelava/bundle.json selects share/bluelava/resources, and
// BLUELAVA_RESOURCES and runfiles are ignored. The explicit option still wins.
unittest
{
    string base = testDirectory("bundled");
    scope (exit) rmdirRecurse(base);
    string executable = buildPath(base, "bin", "bluelava-player");
    string runfiles = buildPath(base, "runfiles");
    string explicitRoot = buildPath(base, "support");
    mkdirRecurse(buildPath(base, "bin"));
    mkdirRecurse(buildPath(base, "share", "bluelava", "resources"));
    mkdirRecurse(buildPath(runfiles, "_main", "resources"));
    mkdirRecurse(buildPath(executable ~ ".runfiles", "_main", "resources"));
    mkdirRecurse(explicitRoot);
    write(buildPath(base, "share", "bluelava", "bundle.json"),
        `{"format": 1, "game": {"identifier": "org.example.orbit", "name": "Orbit"}}`);

    BuiltinResourceSearch search;
    search.executablePath = executable;
    search.environmentRoot = buildPath(base, "no-such-directory");
    search.runfilesDirectory = runfiles;
    BuiltinResourceRoot found;
    assert(findBuiltinResourceRoot(search, found) == BuiltinResourceRootStatus.found);
    assert(found.mode == BuiltinResourceMode.bundled);
    assert(found.bundleMarker == buildPath(base, "share", "bluelava", "bundle.json"));
    assert(found.bundleMarkerError.length == 0);
    assert(found.directory == buildPath(base, "share", "bluelava", "resources"));

    search.explicitRoot = explicitRoot;
    assert(findBuiltinResourceRoot(search, found) == BuiltinResourceRootStatus.found);
    assert(found.mode == BuiltinResourceMode.bundled);
    assert(found.directory == explicitRoot);

    search.explicitRoot = null;
    rmdirRecurse(buildPath(base, "share", "bluelava", "resources"));
    assert(findBuiltinResourceRoot(search, found) == BuiltinResourceRootStatus.notFound);
    assert(found.mode == BuiltinResourceMode.bundled);
}

unittest
{
    string base = testDirectory("content-layout");
    scope (exit) rmdirRecurse(base);
    BuiltinResourceSearch search;
    search.executablePath = buildPath(base, "game");
    search.environmentRoot = buildPath(base, "development");
    mkdirRecurse(search.environmentRoot);
    mkdirRecurse(buildPath(base, "content"));
    BuiltinResourceRoot found;
    assert(findBuiltinResourceRoot(search, found) == BuiltinResourceRootStatus.found);
    assert(found.mode == BuiltinResourceMode.development);

    mkdirRecurse(buildPath(base, "content", "game"));
    assert(findBuiltinResourceRoot(search, found) == BuiltinResourceRootStatus.notFound);
    assert(found.mode == BuiltinResourceMode.bundled);
    assert(found.bundledContentRoot == buildPath(base, "content"));
    assert(found.bundleMarker.length == 0);
    mkdirRecurse(buildPath(base, "resources"));
    assert(findBuiltinResourceRoot(search, found) == BuiltinResourceRootStatus.found);
    assert(found.directory == buildPath(base, "resources"));
    search.explicitRoot = search.environmentRoot;
    assert(findBuiltinResourceRoot(search, found) == BuiltinResourceRootStatus.found);
    assert(found.directory == search.explicitRoot && found.mode == BuiltinResourceMode.bundled);
    assert(found.bundledContentRoot == buildPath(base, "content"));
}

// The marker may name its resource directories, and a flat bundle keeps it beside the executable.
unittest
{
    string base = testDirectory("flat");
    scope (exit) rmdirRecurse(base);
    string executable = buildPath(base, "game", "bluelava-player");
    mkdirRecurse(buildPath(base, "game", "resources"));
    mkdirRecurse(buildPath(base, "game", "engine-resources"));
    mkdirRecurse(buildPath(base, "game", "content", "game"));

    BuiltinResourceSearch search;
    search.executablePath = executable;
    BuiltinResourceRoot found;
    write(buildPath(base, "game", "bundle.json"), `{"format": 1}`);
    assert(findBuiltinResourceRoot(search, found) == BuiltinResourceRootStatus.found);
    assert(found.mode == BuiltinResourceMode.bundled);
    assert(found.directory == buildPath(base, "game", "resources"));

    write(buildPath(base, "game", "bundle.json"),
        `{"format": 1, "resources": ["missing", "engine-resources"]}`);
    assert(findBuiltinResourceRoot(search, found) == BuiltinResourceRootStatus.found);
    assert(found.directory == buildPath(base, "game", "engine-resources"));

    write(buildPath(base, "game", "bundle.json"), `{"format": 1, "resources": ["../outside"]}`);
    assert(findBuiltinResourceRoot(search, found) == BuiltinResourceRootStatus.found);
    assert(found.bundleMarkerError.length != 0);
    assert(found.directory == buildPath(base, "game", "resources"));

    write(buildPath(base, "game", "bundle.json"), `not json`);
    assert(findBuiltinResourceRoot(search, found) == BuiltinResourceRootStatus.found);
    assert(found.mode == BuiltinResourceMode.bundled);
    assert(found.bundleMarkerError.length != 0);

    write(buildPath(base, "game", "bundle.json"), `{"format": 2}`);
    assert(findBuiltinResourceRoot(search, found) == BuiltinResourceRootStatus.found);
    assert(found.bundleMarkerError.length != 0);
}

// An explicit or environment root that does not exist is reported, not skipped.
unittest
{
    string base = testDirectory("invalid");
    scope (exit) rmdirRecurse(base);
    mkdirRecurse(buildPath(base, "bin", "bluelava-player.runfiles", "_main", "resources"));

    BuiltinResourceSearch search;
    search.executablePath = buildPath(base, "bin", "bluelava-player");
    search.explicitRoot = buildPath(base, "missing");
    BuiltinResourceRoot found;
    assert(findBuiltinResourceRoot(search, found) == BuiltinResourceRootStatus.invalidExplicitRoot);
    assert(!found.isFound());

    search.explicitRoot = null;
    search.environmentRoot = buildPath(base, "missing");
    assert(findBuiltinResourceRoot(search, found) == BuiltinResourceRootStatus.invalidEnvironmentRoot);

    search.environmentRoot = null;
    assert(findBuiltinResourceRoot(search, found) == BuiltinResourceRootStatus.found);
}

// A runfiles manifest maps each resource to its own file, for platforms without runfiles trees.
unittest
{
    string base = testDirectory("manifest");
    scope (exit) rmdirRecurse(base);
    writeResource(base, "source/icon.png", "manifest-icon");
    string manifest = buildPath(base, "MANIFEST");
    write(manifest, "_main/player/bluelava-player " ~ buildPath(base, "player") ~ "\n" ~
        "_main/resources/branding/icon.png " ~ buildPath(base, "source/icon.png") ~ "\n");

    BuiltinResourceSearch search;
    search.runfilesManifest = manifest;
    BuiltinResourceRoot found;
    assert(findBuiltinResourceRoot(search, found) == BuiltinResourceRootStatus.found);
    assert(found.directory.length == 0);
    assert(found.manifestFiles.length == 1);

    auto provider = new BuiltinResourceProvider(found);
    assert(provider.retrieve(ResourceId("branding/icon.png")).bytes ==
        cast(immutable(ubyte)[]) "manifest-icon");
    assert(!provider.exists(ResourceId("player/bluelava-player")));
}

// Discovery never consults the working directory, in either mode.
unittest
{
    string base = testDirectory("cwd");
    scope (exit) rmdirRecurse(base);
    mkdirRecurse(buildPath(base, "dev", "bluelava-player.runfiles", "_main", "resources"));
    mkdirRecurse(buildPath(base, "bundle", "bin"));
    mkdirRecurse(buildPath(base, "bundle", "share", "bluelava", "resources"));
    write(buildPath(base, "bundle", "share", "bluelava", "bundle.json"), `{"format": 1}`);
    mkdirRecurse(buildPath(base, "elsewhere", "resources"));
    mkdirRecurse(buildPath(base, "elsewhere", "_main", "resources"));
    write(buildPath(base, "elsewhere", "bundle.json"), `{"format": 1}`);

    BuiltinResourceSearch development;
    development.executablePath = buildPath(base, "dev", "bluelava-player");
    BuiltinResourceSearch bundled;
    bundled.executablePath = buildPath(base, "bundle", "bin", "bluelava-player");

    string original = getcwd();
    chdir(buildPath(base, "elsewhere"));
    scope (exit) chdir(original);
    BuiltinResourceRoot found;
    assert(findBuiltinResourceRoot(development, found) == BuiltinResourceRootStatus.found);
    assert(found.mode == BuiltinResourceMode.development);
    assert(found.directory == buildPath(base, "dev", "bluelava-player.runfiles", "_main", "resources"));
    assert(findBuiltinResourceRoot(bundled, found) == BuiltinResourceRootStatus.found);
    assert(found.mode == BuiltinResourceMode.bundled);
    assert(found.directory == buildPath(base, "bundle", "share", "bluelava", "resources"));

    BuiltinResourceSearch nothing;
    assert(findBuiltinResourceRoot(nothing, found) == BuiltinResourceRootStatus.notFound);
    assert(found.mode == BuiltinResourceMode.development);
}
