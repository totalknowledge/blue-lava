// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.player.dev_cooking;

import bluelava.cooking;
import bluelava.core.context : EngineContext;
import bluelava.player.options : PlayerOptions;
import bluelava.player.dev_selection : SelectionPlaytest;
import bluelava.player.development.session : DevelopmentRequest, DevelopmentSession;
import bluelava.player.player : DevelopmentCookOutput, DevelopmentLiveSession,
    DevelopmentLiveUpdateResult;
import bluelava.wardrobe.package_backend : WardrobePackageBackend;
import std.array : join;
import std.path : buildPath, dirName;

/// Live development updater session backed by `DevelopmentLiveUpdater` and `WardrobePackageBackend`.
final class CookingDevelopmentLiveSession : DevelopmentLiveSession
{
    private DevelopmentLiveUpdater updater;
    private WardrobePackageBackend backend;

    this(string projectPath, CookOptions options = CookOptions.init)
    {
        updater = new DevelopmentLiveUpdater(projectPath, options);
        backend = new WardrobePackageBackend();
    }

    DevelopmentLiveUpdateResult poll(EngineContext context)
    {
        DevelopmentUpdateReport rep = updater.pollAndApply(context, backend);
        DevelopmentLiveUpdateResult result;
        result.checked = rep.checked;
        result.updated = rep.updated;
        result.ok = rep.ok;
        result.requiresRestart = rep.requiresRestart;
        result.changedPackages = rep.changedPackages;
        result.reloadedPointers = rep.reloadedPointers;
        result.errors = rep.errors;
        return result;
    }
}

/// Just-in-time development project cooker injected ONLY into the development Player builds
/// (`bluelava-player-dev` and `bluelava-player-dev-headless`).
/// Production Player binaries never link `bluelava.cooking`.
bool cookDevelopmentProject(const PlayerOptions options, out DevelopmentCookOutput cooked,
    out string error)
{
    ProjectConfig config;
    if (!loadProjectConfig(options.projectPath, config, error))
    {
        return false;
    }
    CookOptions cookOpts;
    cookOpts.buildRootOverride = options.buildDirOverride;
    cookOpts.gameDatabaseNameOverride = options.gameDatabaseNameOverride;
    CookReport report;
    if (options.precookedRoot.length)
    {
        report.contentRoot = buildPath(options.precookedRoot, "content");
        report.modRoot = buildPath(options.precookedRoot, "mod");
        report.ok = true;
    }
    else
    {
        auto cooker = new ContentCooker();
        report = cooker.cookProject(options.projectPath, cookOpts);
    }
    if (!report.ok)
    {
        string[] msgs;
        foreach (d; report.diagnostics)
        {
            if (d.isError)
                msgs ~= d.packageIdentifier ~ " (" ~ d.sourcePath ~ "): " ~ d.message;
        }
        error = msgs.length != 0 ? msgs.join("; ") : "Cooking failed with unknown error";
        return false;
    }
    if (options.runDomain.length || options.runInterface.length)
        cooked.playtest = new SelectionPlaytest(options.runDomain, options.runInterface);
    if (options.designerOverlay || options.designerLink || options.movie.destination.length || options.profileOutput.length)
    {
        DevelopmentRequest request;
        request.movie = options.movie;
        request.overlay = options.designerOverlay;
        request.designerLink = options.designerLink;
        request.profileOutput = options.profileOutput;
        request.profileFrames = options.profileFrames;
        request.captureDirectory = buildPath(dirName(report.contentRoot), "profile");
        request.headless = options.headless;
        cooked.tools = new DevelopmentSession(request);
    }
    cooked.contentRoot = report.contentRoot;
    cooked.modRoot = report.modRoot;
    cooked.developmentTrustEnabled = config.developmentTrustEnabled;
    cooked.liveSession = options.noLiveReload
        ? null : new CookingDevelopmentLiveSession(options.projectPath, cookOpts);
    error = null;
    return true;
}
