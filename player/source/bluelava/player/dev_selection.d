// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.player.dev_selection;

import bluelava.core.context;
import bluelava.modules.ui.api : UiDefinition, UiDefinitionBindingTargetKind, UiFailure, UiStatus, uiCapability;
import bluelava.modules.ui.manager : UiManagerAccess;
import bluelava.player.player : DevelopmentPlaytest, startInterfaces;
import std.algorithm.searching : canFind, startsWith;
import std.array : join;
import std.stdio : stderr;

/// A playtest only changes the initial transition. The session retains the authored manifest,
/// including all domains, prefab instances and screens needed by later transitions.
final class SelectionPlaytest : DevelopmentPlaytest
{
    private string domain;
    private string screen;

    this(string domain, string screen)
    {
        this.domain = domain;
        this.screen = screen;
    }

    private static string screenId(string resource)
    {
        foreach (prefix; ["content://@ui:", "game://@ui:", "@ui:"])
            if (resource.startsWith(prefix))
                return resource[prefix.length .. $];
        return resource;
    }

    private bool resolveScreen(EngineContext context, out StartupUiInterface target,
        ref string[] dependencies, out string error)
    {
        string id = screenId(screen);
        if (!id.length || id.canFind("://"))
        {
            error = "Expected a UI definition ID for --interface.";
            return false;
        }
        foreach (entry; context.session().configuration().startupInterfaces)
        {
            if (screenId(entry.interfaceIdentifier) != id)
                continue;
            if (target.interfaceIdentifier.length)
            {
                error = "Interface '" ~ id ~ "' has multiple startup instances. Choose a domain instead.";
                return false;
            }
            target = entry;
        }
        target.interfaceIdentifier = "content://@ui:" ~ id;
        if (!target.instanceIdentifier.length)
            target.instanceIdentifier = id;
        target.visible = target.enabled = true;

        auto access = cast(UiManagerAccess) context.modules().capabilityProvider(uiCapability);
        if (access is null || access.uiManager() is null)
        {
            error = "Interface '" ~ id ~ "' needs an active bluelava.ui capability and window.";
            return false;
        }
        UiDefinition definition;
        UiFailure failure;
        if (access.uiManager().loadDefinitionResource(target.interfaceIdentifier, definition, failure) != UiStatus.success)
        {
            error = "Cannot load interface '" ~ id ~ "': " ~ failure.describe();
            return false;
        }
        if (!target.domainIdentifier.length)
            target.domainIdentifier = definition.domainIdentifier;
        if (target.domainIdentifier.length)
            dependencies ~= target.domainIdentifier;
        foreach (binding; definition.bindings)
        {
            if (binding.domainIdentifier.length)
            {
                if (!dependencies.canFind(binding.domainIdentifier))
                    dependencies ~= binding.domainIdentifier;
            }
            else if (!target.domainIdentifier.length &&
                (binding.targetKind == UiDefinitionBindingTargetKind.componentProperty ||
                 binding.targetKind == UiDefinitionBindingTargetKind.domainState))
            {
                error = "Interface '" ~ id ~ "' needs a domainIdentifier for binding '" ~
                    binding.controlIdentifier ~ "'.";
                return false;
            }
        }
        return true;
    }

    bool start(EngineContext context, out string error)
    {
        auto session = context.session();
        auto menus = session.effectiveMenuDomains();
        auto levels = session.effectiveGameplayDomains();
        string[] dependencies;
        StartupUiInterface[] interfaces;
        if (screen.length)
        {
            StartupUiInterface target;
            if (!resolveScreen(context, target, dependencies, error))
                return false;
            interfaces = [target];
        }
        else
        {
            dependencies = [domain];
            // Global UI (including script-controlled HUDs) and this domain's own screens.
            foreach (entry; session.configuration().startupInterfaces)
            {
                if (entry.domainIdentifier.length && entry.domainIdentifier != domain)
                    continue;
                // The Designer's "Show at startup" screen belongs to project launch.
                if (!entry.domainIdentifier.length && entry.instanceIdentifier == "bluelava.designer.startup" &&
                    levels.canFind(domain))
                    continue;
                interfaces ~= entry;
            }
        }

        string[] selectedLevels;
        foreach (id; dependencies)
        {
            if (levels.canFind(id))
                selectedLevels ~= id;
            else if (!menus.canFind(id))
            {
                error = "Domain '" ~ id ~ "' is not runnable. Check startupDomains and session membership. " ~
                    "Available domains: " ~ (menus ~ levels).join(", ");
                return false;
            }
        }

        // As in a normal launch, screens that need no domain open before any domain starts, so a level's scripts
        // can find them as they start.
        StartupUiInterface[] early, late;
        foreach (entry; interfaces)
        {
            if (entry.domainIdentifier.length || (screen.length && dependencies.length))
                late ~= entry;
            else
                early ~= entry;
        }
        if (!startInterfaces(context, early, error))
            return false;

        // Menu domains are the persistent shell, also used by gameplay and pause screens.
        if (menus.length)
        {
            auto menu = session.enterMainMenu();
            if (!menu.ok())
            {
                error = "Cannot start menu domains: " ~ menu.error;
                return false;
            }
        }
        if (selectedLevels.length)
        {
            string[] disabled;
            scope (exit)
                foreach (id; disabled)
                    session.setGameplayDomainEnabled(id, true);
            foreach (id; session.enabledGameplayDomains())
                if (!selectedLevels.canFind(id))
                {
                    session.setGameplayDomainEnabled(id, false);
                    disabled ~= id;
                }
            auto result = session.startNewGame();
            if (!result.ok())
            {
                error = "Cannot start " ~ selectedLevels.join(", ") ~ ": " ~ result.error;
                return false;
            }
        }
        if (!startInterfaces(context, late, error))
            return false;
        stderr.writeln("bluelava-player: playtesting ", screen.length ? "interface " ~ screen : "domain " ~ domain,
            " (", session.state(), ").");
        return true;
    }
}
