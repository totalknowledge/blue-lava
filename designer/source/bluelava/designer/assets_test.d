// SPDX-License-Identifier: GPL-3.0-or-later
module bluelava.designer.assets_test;

import bluelava.designer.assets;
import bluelava.designer.interface_designer : InterfaceDocument;
import std.algorithm : canFind;
import std.file;
import std.path : buildPath;
import std.uuid : randomUUID;

unittest
{
    import bluelava.cooking.cooker : ContentCooker;
    import std.base64 : Base64;
    import std.conv : to;
    import std.process : environment, execute;
    auto project = buildPath(tempDir, randomUUID().toString());
    auto root = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(root, "asset", "icons"));
    scope(exit) rmdirRecurse(project);
    write(buildPath(project, "project.json"), `{"projectIdentifier":"asset-check"}`);
    write(buildPath(root, "manifest.json"), `{"identifier":"asset-check","title":"Assets","version":"1.0.0",
        "license":"MIT","supportedEnvironments":["client"],
        "requiredCapabilities":["bluelava.window","bluelava.input","bluelava.ui"],
        "startupDomains":[{"identifier":"menu","stepMode":"fixed"}]}`);
    mkdir(buildPath(root, "ui"));
    mkdir(buildPath(root, "script"));
    auto from = buildPath(root, "asset", "play.png");
    auto target = buildPath(root, "asset", "icons", "start.png");
    auto data = Base64.decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=");
    write(from, data);
    auto script = buildPath(root, "script", "menu.js");
    write(script, "show('play.png')");
    auto screens = [buildPath(root,"ui","a.json"), buildPath(root,"ui","b.json")];
    string[] originals;
    foreach (file; screens)
    {
        import std.path : stripExtension, baseName;
        originals ~= `{"identifier":"` ~ stripExtension(baseName(file)) ~
            `","root":{"kind":"label","identifier":"play","image":"content://@asset:play.png","text":"play.png"}}`;
        write(file, originals[$-1]);
    }
    string error;
    import bluelava.designer.edit_history : EditHistory, captureFiles;
    auto history = new EditHistory;
    write(screens[0], originals[0] ~ "\n");
    auto before = captureFiles([screens[0]]);
    write(screens[0], originals[0]);
    assert(history.record("Edit screen", before));
    assert(previewAsset(root, "@ui:a", "", false).source == "ui/a.json");
    auto plan = previewAsset(root, "@asset:play.png", "asset/icons/start.png", false);
    assert(plan.ready && plan.report.canFind("menu.js") && plan.report.canFind("a.json") &&
        plan.report.canFind("b.json"), plan.report);
    assert(!previewAsset(root, "play.png", "", true).ready);
    assert(!previewAsset(root, "play.png", "asset/../bad.png", false).ready);
    write(target, "taken");
    assert(!previewAsset(root, "play.png", plan.destination, false).ready);
    assert(!applyAsset(plan, false, error));
    assert(readText(target) == "taken" && read(from) == data);
    foreach (i, file; screens) assert(readText(file) == originals[i]);
    remove(target);
    write(screens[1], originals[1] ~ " ");
    assert(!applyAsset(plan, false, error));
    assert(!exists(target) && read(from) == data && readText(screens[0]) == originals[0]);
    write(screens[1], originals[1]);
    assert(applyAsset(plan, false, error), error);
    plan.protectHistory(history);
    string label;
    assert(!history.undo(label, error));
    assert(!exists(from) && read(target) == data && readText(script) == "show('play.png')");
    foreach (file; screens)
    {
        assert(InterfaceDocument.load(file, error) !is null, error);
        assert(readText(file).canFind("content://@asset:icons/start.png"));
        assert(readText(file).canFind("\"play.png\""));
    }
    import bluelava.designer.projects : linkScreen;
    import bluelava.wardrobe.resource : WardrobeResourceProvider;
    import bluelava.core.prefab_model : Prefab;
    foreach (name; ["a", "b"])
        assert(linkScreen(root, "content://@ui:" ~ name, null, null, error), error);
    auto index = EntityResources.scan(root);
    assert(index.owners["asset/icons/start.png"].length == 2);
    assert(index.affected("asset/icons/start.png").canFind("screen-a"));
    auto cooker = new ContentCooker;
    auto report = cooker.cookProject(project);
    assert(report.ok, report.diagnostics.to!string);
    {
        auto db = WardrobeResourceProvider.open(report.packages[0].databasePath);
        assert(db !is null);
        scope (exit) db.destroy();
        foreach (name; ["a", "b"])
        {
            Prefab prefab;
            assert(db.loadPrefab("screen-" ~ name, prefab, error), error);
            assert(prefab.entities[0].interfaces == ["content://@ui:" ~ name]);
        }
    }
    // Opt in on a desktop with a window system and a development Player.
    auto player = environment.get("BLUELAVA_ASSET_TEST_PLAYER", "");
    if (player.length)
        foreach (screen; ["a", "b"])
        {
            auto result = execute([player, "--project", project, "--interface", screen,
                "--no-live-reload", "--frames", "10"]);
            assert(result.status == 0, result.output);
            import std.stdio : writeln;
            writeln("Player completed 10 frames for screen ", screen);
        }
    assert(applyAsset(plan, true, error), error);
    assert(history.undo(label, error), error);
    assert(history.redo(label, error), error);
    assert(read(from) == data && !exists(target));
    foreach (i, file; screens) assert(readText(file) == originals[i]);
    assert(applyAsset(plan, false, error), error);
    assert(applyAsset(plan, true, error), error);
    write(target, data);
    auto deletion = previewAsset(root, "asset/icons/start.png", "", true);
    assert(deletion.ready, deletion.report);
    assert(applyAsset(deletion, false, error) && !exists(target), error);
    assert(applyAsset(deletion, true, error) && read(target) == data, error);
}
