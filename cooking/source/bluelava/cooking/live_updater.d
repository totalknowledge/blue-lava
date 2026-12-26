// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.cooking.live_updater;

import bluelava.cooking.cooker;
import bluelava.cooking.project_model;
import bluelava.core.content_package : ContentPackageBackend;
import bluelava.core.context : EngineContext;
import bluelava.core.resource : ResourceProvider;
import std.string : indexOf;

/// Structured report for an interactive development recook and cache invalidation pass.
struct DevelopmentUpdateReport
{
    bool checked = false;
    bool updated = false;
    bool ok = true;
    bool requiresRestart = false;
    string[] changedPackages;
    string[] reloadedPointers;
    string[] errors;
}

/// Interactive development update coordinator.
///
/// Detects source changes, triggers incremental `ContentCooker` recooking into staged
/// Wardrobe databases (retaining previous valid cooked databases on failure and never
/// mutating open read-only databases in place), coordinates controlled read-only provider
/// reopening, invalidates affected `ResourceCache` entries, and reports when a change
/// requires a controlled restart.
final class DevelopmentLiveUpdater
{
    private string projectRoot;
    private CookOptions cookOptions;
    private ContentCooker cooker;

    this(string projectDirectory, CookOptions options = CookOptions.init)
    {
        projectRoot = projectDirectory;
        cookOptions = options;
        cooker = new ContentCooker();
    }

    /// Runs an incremental check-and-recook pass against `projectRoot` and applies any
    /// safely reloadable package updates to `engine`.
    DevelopmentUpdateReport pollAndApply(EngineContext engine, ContentPackageBackend backend)
    {
        DevelopmentUpdateReport report;
        report.checked = true;
        report.ok = true;

        CookReport cookRep = cooker.cookProject(projectRoot, cookOptions);
        bool releasedProviders = false;
        version (Windows)
        {
            // A read-only provider keeps the cooked directory open, and Windows
            // refuses to rename that directory until those handles are closed.
            if (!cookRep.ok && engine !is null && !engine.isDestroyed() && backend !is null
                && cookedDatabaseSwapBlocked(cookRep))
            {
                string releaseErr;
                if (!engine.packages().releaseActiveProvidersForReplacement(releaseErr))
                {
                    report.ok = false;
                    report.errors ~= releaseErr;
                    return report;
                }
                releasedProviders = true;
                cookRep = cooker.cookProject(projectRoot, cookOptions);
            }
        }
        if (!cookRep.ok)
        {
            report.ok = false;
            foreach (d; cookRep.diagnostics)
            {
                if (d.isError)
                {
                    report.errors ~= d.packageIdentifier ~ ": " ~ d.sourcePath ~ ": " ~ d.message;
                }
            }
        }

        foreach (ref pkg; cookRep.packages)
        {
            if (!pkg.ok)
            {
                continue;
            }
            if (pkg.reused && pkg.cookedCount == 0 && pkg.deletedCount == 0)
            {
                continue;
            }
            report.updated = true;
            report.changedPackages ~= pkg.packageIdentifier;

            if (engine is null || engine.isDestroyed() || backend is null)
            {
                continue;
            }
            if (!engine.packages().isPackageActive(pkg.packageIdentifier))
            {
                continue;
            }

            // Reopen a fresh shared read-only Wardrobe provider for the newly swapped database
            // and coordinate replacement + ResourceCache invalidation through Core.
            ResourceProvider freshProvider;
            string openErr;
            if (!backend.openPackageProvider(pkg.databasePath, freshProvider, openErr))
            {
                report.ok = false;
                report.errors ~= "Failed to reopen updated package '" ~
                    pkg.packageIdentifier ~ "': " ~ openErr;
                continue;
            }

            string[] affectedPointers = pkg.changedPointers.dup ~ pkg.deletedPointers.dup;
            string reloadErr;
            bool pkgNeedsRestart = false;
            if (!engine.packages().reloadPackageProvider(pkg.packageIdentifier,
                freshProvider, affectedPointers, reloadErr, pkgNeedsRestart))
            {
                backend.closePackageProvider(freshProvider);
                report.ok = false;
                report.errors ~= reloadErr;
                continue;
            }
            if (pkgNeedsRestart)
            {
                report.requiresRestart = true;
            }
            report.reloadedPointers ~= affectedPointers;
        }

        if (releasedProviders && engine !is null && !engine.isDestroyed() && backend !is null)
        {
            string restoreErr;
            if (!engine.packages().restoreReleasedProviders(backend, restoreErr))
            {
                report.ok = false;
                report.errors ~= restoreErr;
            }
        }

        return report;
    }
}

private bool cookedDatabaseSwapBlocked(const CookReport cookRep)
{
    foreach (d; cookRep.diagnostics)
    {
        if (d.isError && d.message.indexOf("Failed to activate cooked database") >= 0)
        {
            return true;
        }
    }
    return false;
}
