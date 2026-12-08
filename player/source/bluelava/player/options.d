// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.player.options;

import bluelava.modules.graphics.api : graphicsCapability;
import bluelava.modules.input.api : inputCapability;
import bluelava.modules.scene.api : sceneCapability;
import bluelava.modules.ui.api : uiCapability;
import bluelava.modules.window.api : windowCapability;
import std.algorithm.searching : findSplit;
import std.conv : ConvException, to;

enum playerUsage = `Usage: bluelava-player [options]

  --game PATH                Load the game from the Wardrobe database at PATH (read-only).
  --content-root PATH        Discover bundled game and expansion packages under PATH (and sibling mod/).
  --project PATH             Run interactively from a development project (development Player build only).
  --mod-dir PATH             Additional directory of cooked mod packages to discover. Repeat for more.
  --expansion ID             Enable discovered expansion ID. Repeat for more.
  --disable-expansion ID     Disable discovered expansion ID. Repeat for more.
  --mod ID                   Enable discovered mod ID. Repeat for more.
  --disable-mod ID           Disable discovered mod ID. Repeat for more.
  --mod-order ID1,ID2,...    Preferred content package activation order.
  --publisher-key HEX        32-byte Ed25519 publisher public key (64 hex chars) for package verification.
  --dev-trust                Enable development trust for cooked dev packages (development Player only).
  --build-dir PATH           Override cooked output directory when running --project (dev Player only).
  --game-db-name NAME        Override base game Wardrobe database name when running --project (dev Player only).
  --live-reload-interval-ms MS
                             Poll development project sources every MS milliseconds (0 = every tick; dev only).
  --no-live-reload           Disable runtime live recooking and reload (development Player only).
  --manifest ID              Use manifest ID from the game database. Required when it holds several.
  --user-config PATH         Apply user preferences from the Wardrobe database at PATH (read-only).
  --save-store ID=PATH       Mount a writable Wardrobe persistence store for destination ID. Repeat for more.
  --load-save SCOPE=SAVE     Restore SAVE for persistence scope SCOPE at startup. Repeat for more.
  --continue-game            Continue the most recent applicable saved game at startup.
  --new-game                 Start a new game without restoring saved state.
  --no-local-authority       Disable local authoritative persistence (client-only persistence mode).
  --module PATH              Load a native module from PATH. Repeat for more.
  --allow-mod ID             Authorize the native modules, scripts and shaders of public mod ID.
                             Overrides the user preferences database. Repeat for more.
  --deny-mod ID              Refuse the native modules, scripts and shaders of public mod ID.
                             Overrides the user preferences database and --allow-mod.
  --no-scripts               Disable gameplay and document scripts.
  --headless                 Run without window, input and UI capabilities.
  --frames N                 Stop after N runtime ticks.
  --title TEXT               Window title. Defaults to the game's title.
  --icon RESOURCE            Window icon resource, such as builtin://branding/icon.png.
                             Defaults to the game's icon, then to Blue Lava's icon.
  --resources PATH           Directory of Blue Lava's built-in resources (builtin://).
                             Overrides BLUELAVA_RESOURCES and the installed location.
  --size WIDTHxHEIGHT        Window size in logical pixels.
  --capability ID            Request a capability. Repeat for more. Replaces the default set,
                             or adds to the game's capabilities when a game is loaded.
  --provider CAPABILITY=ID   Use module ID to provide CAPABILITY.
  --help                     Show this help.`;

immutable string[] defaultClientCapabilities = [windowCapability, inputCapability, graphicsCapability,
    uiCapability, sceneCapability];

/// Capabilities requested by default without a client. Graphics is left out because it needs a
/// Vulkan device; request it with --capability to render offscreen targets.
immutable string[] defaultHeadlessCapabilities = [sceneCapability];

struct PlayerSaveSelection
{
    string scopeIdentifier;
    string saveIdentifier;
}

struct PlayerOptions
{
    bool showHelp;
    bool headless;
    ulong frames;
    string title;
    string iconResource;
    string resourceRoot;
    uint width = 1280;
    uint height = 720;
    string[] capabilities;
    string[string] providers;
    string gamePath;
    string contentRoot;
    string projectPath;
    string[] modDirs;
    string[] enabledExpansions;
    string[] disabledExpansions;
    string[] enabledMods;
    string[] disabledMods;
    string[] activationOrder;
    string[] publisherKeysHex;
    bool devTrust;
    string buildDirOverride;
    string gameDatabaseNameOverride;
    ulong liveReloadIntervalMs = 250;
    bool hasLiveReloadInterval;
    bool noLiveReload;
    string manifestIdentifier;
    string userConfigPath;
    string[string] saveStores;
    PlayerSaveSelection[] loadSaves;
    bool continueGame;
    bool newGame;
    bool localAuthority = true;
    string[] modulePaths;
    string[] allowedMods;
    string[] deniedMods;
    bool noScripts;
}

const(string)[] requestedCapabilities(const PlayerOptions options)
{
    if (options.capabilities.length != 0)
        return options.capabilities;
    return options.headless ? defaultHeadlessCapabilities : defaultClientCapabilities;
}

bool parsePlayerOptions(const string[] arguments, out PlayerOptions options, out string error)
{
    for (size_t index = 0; index < arguments.length; ++index)
    {
        string argument = arguments[index];
        if (argument == "--help")
        {
            options.showHelp = true;
            continue;
        }
        if (argument == "--headless")
        {
            options.headless = true;
            continue;
        }
        if (argument == "--no-scripts")
        {
            options.noScripts = true;
            continue;
        }
        if (argument == "--new-game")
        {
            options.newGame = true;
            continue;
        }
        if (argument == "--continue-game")
        {
            options.continueGame = true;
            continue;
        }
        if (argument == "--no-local-authority")
        {
            options.localAuthority = false;
            continue;
        }
        if (argument == "--dev-trust")
        {
            options.devTrust = true;
            continue;
        }
        if (argument == "--no-live-reload")
        {
            options.noLiveReload = true;
            continue;
        }

        if (argument != "--frames" && argument != "--title" && argument != "--icon" &&
            argument != "--resources" && argument != "--size" &&
            argument != "--capability" && argument != "--provider" &&
            argument != "--game" && argument != "--content-root" && argument != "--project" &&
            argument != "--mod-dir" && argument != "--expansion" &&
            argument != "--disable-expansion" && argument != "--mod" &&
            argument != "--disable-mod" && argument != "--mod-order" &&
            argument != "--publisher-key" && argument != "--live-reload-interval-ms" &&
            argument != "--build-dir" && argument != "--game-db-name" &&
            argument != "--manifest" && argument != "--user-config" &&
            argument != "--save-store" && argument != "--load-save" &&
            argument != "--module" && argument != "--allow-mod" && argument != "--deny-mod")
        {
            error = "Unknown option '" ~ argument ~ "'.";
            return false;
        }
        if (index + 1 >= arguments.length)
        {
            error = "Option '" ~ argument ~ "' requires a value.";
            return false;
        }
        string value = arguments[++index];

        try
        {
            if (argument == "--frames")
            {
                options.frames = value.to!ulong;
                if (options.frames == 0)
                {
                    error = "--frames must be greater than zero.";
                    return false;
                }
            }
            else if (argument == "--title")
            {
                options.title = value;
            }
            else if (argument == "--icon")
            {
                if (value.length == 0)
                {
                    error = "--icon requires a resource identifier.";
                    return false;
                }
                options.iconResource = value;
            }
            else if (argument == "--resources")
            {
                if (value.length == 0)
                {
                    error = "--resources requires a directory.";
                    return false;
                }
                options.resourceRoot = value;
            }
            else if (argument == "--size")
            {
                auto parts = value.findSplit("x");
                if (parts[1].length == 0)
                {
                    error = "--size must look like 1280x720.";
                    return false;
                }
                options.width = parts[0].to!uint;
                options.height = parts[2].to!uint;
                if (options.width == 0 || options.height == 0)
                {
                    error = "--size dimensions must be greater than zero.";
                    return false;
                }
            }
            else if (argument == "--game")
            {
                options.gamePath = value;
            }
            else if (argument == "--content-root")
            {
                if (value.length == 0)
                {
                    error = "--content-root requires a directory path.";
                    return false;
                }
                options.contentRoot = value;
            }
            else if (argument == "--project")
            {
                if (value.length == 0)
                {
                    error = "--project requires a development project directory.";
                    return false;
                }
                options.projectPath = value;
            }
            else if (argument == "--mod-dir")
            {
                if (value.length == 0)
                {
                    error = "--mod-dir requires a directory path.";
                    return false;
                }
                options.modDirs ~= value;
            }
            else if (argument == "--expansion")
            {
                options.enabledExpansions ~= value;
            }
            else if (argument == "--disable-expansion")
            {
                options.disabledExpansions ~= value;
            }
            else if (argument == "--mod")
            {
                options.enabledMods ~= value;
            }
            else if (argument == "--disable-mod")
            {
                options.disabledMods ~= value;
            }
            else if (argument == "--mod-order")
            {
                import std.array : split;
                foreach (part; value.split(","))
                    if (part.length != 0) options.activationOrder ~= part;
            }
            else if (argument == "--publisher-key")
            {
                if (value.length != 64)
                {
                    error = "--publisher-key must be a 64-character hex Ed25519 public key.";
                    return false;
                }
                options.publisherKeysHex ~= value;
            }
            else if (argument == "--live-reload-interval-ms")
            {
                options.liveReloadIntervalMs = value.to!ulong;
                options.hasLiveReloadInterval = true;
            }
            else if (argument == "--build-dir")
            {
                if (value.length == 0)
                {
                    error = "--build-dir requires a directory path.";
                    return false;
                }
                options.buildDirOverride = value;
            }
            else if (argument == "--game-db-name")
            {
                if (value.length == 0)
                {
                    error = "--game-db-name requires a database identifier.";
                    return false;
                }
                options.gameDatabaseNameOverride = value;
            }
            else if (argument == "--manifest")
            {
                options.manifestIdentifier = value;
            }
            else if (argument == "--user-config")
            {
                options.userConfigPath = value;
            }
            else if (argument == "--save-store")
            {
                auto parts = value.findSplit("=");
                if (parts[0].length == 0 || parts[1].length == 0 || parts[2].length == 0)
                {
                    error = "--save-store must look like saves=/path/to/saves.wdb.";
                    return false;
                }
                options.saveStores[parts[0]] = parts[2];
            }
            else if (argument == "--load-save")
            {
                auto parts = value.findSplit("=");
                if (parts[0].length == 0 || parts[1].length == 0 || parts[2].length == 0)
                {
                    error = "--load-save must look like world=slot-1.";
                    return false;
                }
                options.loadSaves ~= PlayerSaveSelection(parts[0], parts[2]);
            }
            else if (argument == "--module")
            {
                options.modulePaths ~= value;
            }
            else if (argument == "--allow-mod" || argument == "--deny-mod")
            {
                if (value.length == 0)
                {
                    error = argument ~ " requires a mod identifier.";
                    return false;
                }
                if (argument == "--allow-mod")
                    options.allowedMods ~= value;
                else
                    options.deniedMods ~= value;
            }
            else if (argument == "--capability")
            {
                if (value.length == 0)
                {
                    error = "--capability requires an identifier.";
                    return false;
                }
                options.capabilities ~= value;
            }
            else
            {
                auto parts = value.findSplit("=");
                if (parts[0].length == 0 || parts[1].length == 0 || parts[2].length == 0)
                {
                    error = "--provider must look like bluelava.window=bluelava.window.sulfur.";
                    return false;
                }
                options.providers[parts[0]] = parts[2];
            }
        }
        catch (ConvException)
        {
            error = "Option '" ~ argument ~ "' has an invalid value '" ~ value ~ "'.";
            return false;
        }
    }
    return true;
}
