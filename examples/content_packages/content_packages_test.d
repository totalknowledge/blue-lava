// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.examples.content_packages_test;

import bluelava.cooking;
import bluelava.core.manifest : ContentPackageKind;
import std.digest : LetterCase, toHexString;
import std.file : copy, dirEntries, exists, isDir, isFile, mkdirRecurse, read, remove,
    rmdirRecurse, SpanMode, tempDir, write;
import std.path : absolutePath, buildPath, dirName, relativePath;
import std.process : execute;
import std.string : indexOf;
import std.uuid : randomUUID;

private void copyTree(string srcDir, string dstDir)
{
    string absSrc = absolutePath(srcDir);
    mkdirRecurse(dstDir);
    foreach (entry; dirEntries(absSrc, SpanMode.depth))
    {
        string rel = relativePath(absolutePath(entry.name), absSrc);
        string dst = buildPath(dstDir, rel);
        if (entry.isDir)
            mkdirRecurse(dst);
        else if (entry.isFile)
        {
            mkdirRecurse(dirName(dst));
            copy(entry.name, dst);
        }
    }
}

private void safeRemove(string p)
{
    if (exists(p)) { try remove(p); catch (Exception) {} }
}

private struct ExampleSigner
{
    string dir;
    string privPem;
    ubyte[32] pubKey;

    static bool create(string root, out ExampleSigner s)
    {
        s.dir = buildPath(root, "signer");
        mkdirRecurse(s.dir);
        s.privPem = buildPath(s.dir, "priv.pem");
        string pubDer = buildPath(s.dir, "pub.der");
        if (execute(["openssl", "genpkey", "-algorithm", "ED25519", "-out", s.privPem]).status != 0)
            return false;
        if (execute(["openssl", "pkey", "-in", s.privPem, "-pubout", "-outform", "DER",
            "-out", pubDer]).status != 0)
            return false;
        auto der = cast(const(ubyte)[]) read(pubDer);
        if (der.length < 32) return false;
        s.pubKey[] = der[$ - 32 .. $];
        return true;
    }

    bool sign(const(ubyte)[] msg, out ubyte[64] sig, out string error)
    {
        string inPath = buildPath(dir, "in-" ~ randomUUID().toString() ~ ".bin");
        string outPath = buildPath(dir, "sig-" ~ randomUUID().toString() ~ ".bin");
        scope (exit) { safeRemove(inPath); safeRemove(outPath); }
        write(inPath, msg);
        auto res = execute(["openssl", "pkeyutl", "-sign", "-inkey", privPem,
            "-rawin", "-in", inPath, "-out", outPath]);
        if (res.status != 0) { error = res.output; return false; }
        auto bytes = cast(const(ubyte)[]) read(outPath);
        if (bytes.length != 64) { error = "bad sig length"; return false; }
        sig[] = bytes[0 .. 64];
        error = null;
        return true;
    }
}

unittest
{
    string work = buildPath(tempDir(), "bluelava-example-pkg-" ~ randomUUID().toString());
    mkdirRecurse(work);
    scope (exit) rmdirRecurse(work);

    string srcProject = "examples/content_packages/frontier";
    assert(exists(srcProject) && isDir(srcProject));

    string devProject = buildPath(work, "frontier");
    copyTree(srcProject, devProject);

    string devPlayer = "player/bluelava-player-dev-headless";
    string prodPlayer = "player/bluelava-player-headless";
    assert(exists(devPlayer));
    assert(exists(prodPlayer));

    // 1. Launch Development Player directly from the editable file-based project!
    //    Performs initial just-in-time cooking into `build/` and runs the game!
    auto devRun1 = execute([
        devPlayer,
        "--project", devProject,
        "--dev-trust",
        "--expansion", "northern-reaches",
        "--mod", "enhanced-weather",
        "--frames", "2",
    ]);
    assert(devRun1.status == 0, "devPlayer run 1 failed:\n" ~ devRun1.output);
    assert(exists(buildPath(devProject, "build", "content", "game", "frontier", ".catalog.drw")));
    assert(exists(buildPath(devProject, "build", "content", "expansion", "northern-reaches",
        "northern-reaches", ".catalog.drw")));
    assert(exists(buildPath(devProject, "build", "mod", "enhanced-weather",
        "enhanced-weather", ".catalog.drw")));

    // 2. Second Development Player launch reuses unchanged cooked databases cleanly!
    auto devRun2 = execute([
        devPlayer,
        "--project", devProject,
        "--dev-trust",
        "--expansion", "northern-reaches",
        "--mod", "enhanced-weather",
        "--frames", "2",
    ]);
    assert(devRun2.status == 0, "devPlayer run 2 failed:\n" ~ devRun2.output);

    // 3. Cook with Ed25519 signature for official expansion and assemble a production bundle!
    ExampleSigner signer;
    assert(ExampleSigner.create(work, signer));
    CookOptions prodCookOpts;
    prodCookOpts.forceRecook = true;
    prodCookOpts.packageSigners["northern-reaches"] = &signer.sign;

    auto cooker = new ContentCooker();
    CookReport prodCook = cooker.cookProject(devProject, prodCookOpts);
    assert(prodCook.ok);

    string bundleDir = buildPath(work, "frontier-bundle");
    string err;
    assert(ContentCooker.assembleBundle(prodCook, bundleDir, err), err);

    // Delete the entire development source project to prove production bundle is 100% self-contained!
    rmdirRecurse(devProject);
    assert(!exists(devProject));
    assert(!exists(buildPath(bundleDir, "project")));

    // 4. Launch PRODUCTION Player (zero dependency on //cooking!) against the bundled distribution!
    string pubKeyHex = toHexString!(LetterCase.lower)(signer.pubKey)[].idup;
    auto prodRun = execute([
        prodPlayer,
        "--content-root", buildPath(bundleDir, "content"),
        "--publisher-key", pubKeyHex,
        "--expansion", "northern-reaches",
        "--mod", "enhanced-weather",
        "--frames", "2",
    ]);
    assert(prodRun.status == 0, "prodPlayer bundled run failed:\n" ~ prodRun.output);

    // 5. Production Player explicitly rejects `--project` (never silently switches to dev mode)!
    auto prodRejectsDev = execute([
        prodPlayer,
        "--project", bundleDir,
        "--frames", "1",
    ]);
    assert(prodRejectsDev.status != 0);
    assert(prodRejectsDev.output.indexOf("development Player") >= 0, prodRejectsDev.output);

    // 6. Standalone third-party mod project referencing an external base game!
    string standaloneModProj = buildPath(work, "standalone-mod");
    mkdirRecurse(buildPath(standaloneModProj, "project", "asset"));
    write(buildPath(standaloneModProj, "project.json"), `{
        "projectIdentifier": "custom-clouds",
        "displayName": "Custom Clouds Mod",
        "externalBaseGamePath": "` ~ buildPath(bundleDir, "content", "game", "frontier") ~ `"
    }`);
    write(buildPath(standaloneModProj, "project", "manifest.json"), `{
        "identifier": "custom-clouds",
        "title": "Custom Clouds",
        "description": "Independently developed mod referencing installed Frontier",
        "author": "Independent Modder",
        "license": "MIT",
        "version": "1.0.0",
        "packageKind": "mod",
        "targetGameIdentifier": "frontier",
        "supportedEnvironments": ["headless", "client"]
    }`);
    write(buildPath(standaloneModProj, "project", "asset", "sky.txt"), "standalone-mod-clouds");

    CookReport modCook = cooker.cookProject(standaloneModProj);
    assert(modCook.ok);
    assert(modCook.packages.length == 1);
    assert(modCook.packages[0].kind == ContentPackageKind.mod);
    assert(exists(buildPath(standaloneModProj, "build", "mod", "custom-clouds",
        "custom-clouds", ".catalog.drw")));

    // Load the standalone cooked mod into production Player via `--mod-dir`!
    auto prodWithStandaloneMod = execute([
        prodPlayer,
        "--content-root", buildPath(bundleDir, "content"),
        "--publisher-key", pubKeyHex,
        "--mod-dir", buildPath(standaloneModProj, "build", "mod"),
        "--mod", "custom-clouds",
        "--frames", "2",
    ]);
    assert(prodWithStandaloneMod.status == 0,
        "prodPlayer with standalone mod failed:\n" ~ prodWithStandaloneMod.output);
}
