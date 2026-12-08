// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.player.dev_cooking;

import bluelava.cooking;
import bluelava.player.options : PlayerOptions;
import bluelava.player.player : DevelopmentCookOutput;
import std.array : join;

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
    auto cooker = new ContentCooker();
    CookReport report = cooker.cookProject(options.projectPath);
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
    cooked.contentRoot = report.contentRoot;
    cooked.modRoot = report.modRoot;
    cooked.developmentTrustEnabled = config.developmentTrustEnabled;
    error = null;
    return true;
}
