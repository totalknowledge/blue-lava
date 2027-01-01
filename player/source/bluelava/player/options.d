// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.player.options;

import bluelava.application.options : ApplicationOptions, applicationValueOptions, finalizeNetworkOptions,
    networkUsage, parseApplicationValue, remoteAuthorityUsage, remoteAuthorityValueOptions;
public import bluelava.application.options : PlayerSaveSelection;

import bluelava.modules.graphics.api : graphicsCapability;
import bluelava.modules.input.api : inputCapability;
import bluelava.modules.scene.api : sceneCapability;
import bluelava.modules.ui.api : uiCapability;
import bluelava.modules.window.api : windowCapability;
import std.algorithm.searching : canFind, findSplit;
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
  --user-config PATH         Use the Wardrobe database at PATH for user preferences.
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
  --resources PATH           Directory of Blue Lava's built-in resources (builtin://).
                             Overrides BLUELAVA_RESOURCES and the installed location.
  --size WIDTHxHEIGHT        Window size in logical pixels.
  --capability ID            Request a capability. Repeat for more. Replaces the default set,
                             or adds to the game's capabilities when a game is loaded.
  --provider CAPABILITY=ID   Use module ID to provide CAPABILITY.
  --help                     Show this help.` ~ remoteAuthorityUsage ~ networkUsage;

immutable string[] defaultClientCapabilities = [windowCapability, inputCapability, graphicsCapability,
    uiCapability, sceneCapability];

/// Capabilities requested by default without a client. Graphics is left out because it needs a
/// Vulkan device; request it with --capability to render offscreen targets.
immutable string[] defaultHeadlessCapabilities = [sceneCapability];

struct MovieOptions
{
    string destination;
    uint width, height, fps, count;
    bool audio;

    string problem() const
    {
        import std.path : extension;
        import std.string : toLower;
        if (!destination.length || extension(destination).toLower != ".webm")
            return "Choose a .webm destination with --record.";
        if (width < 16 || height < 16 || width > 8192 || height > 8192 || width % 2 || height % 2)
            return "Recording needs even --size dimensions from 16 to 8192.";
        if (!fps || fps > 120) return "Choose --record-fps from 1 to 120.";
        if (!count || count > 1_000_000) return "Choose --record-frames from 1 to 1000000.";
        return null;
    }
}

struct PlayerOptions
{
    ApplicationOptions application;
    alias application this;
    bool showHelp;
    bool headless;
    string resourceRoot;
    uint width = 1280;
    uint height = 720;
    bool sizeGiven;
    string projectPath;
    bool devTrust;
    string precookedRoot;
    string buildDirOverride;
    string gameDatabaseNameOverride;
    ulong liveReloadIntervalMs = 250;
    bool hasLiveReloadInterval;
    bool noLiveReload;
    string runDomain;
    string runInterface;
    /// Show the development tools inside the game's window.
    bool designerOverlay;
    MovieOptions movie;
    /// Standard input and output connect the run to the Designer that started it.
    bool designerLink;
    string profileOutput;
    uint profileFrames;
}

const(string)[] requestedCapabilities(const PlayerOptions options)
{
    if (options.capabilities.length != 0)
        return options.capabilities;
    return options.headless ? defaultHeadlessCapabilities : defaultClientCapabilities;
}

private enum playerValueOptions = ["--resources", "--size", "--project",
    "--live-reload-interval-ms", "--build-dir", "--game-db-name"];

enum playtestUsage = `
  --domain ID                Playtest one domain in the project.
  --interface ID             Playtest a UI definition and its declared domains.
                             Use one selection, without save restoration or --new-game.
  --designer-overlay         Show live instances, script breakpoints and frame times inside the
                             game's window. F10 hides and shows them. Needs --project and a window.
  --record FILE              Capture gameplay to a new .webm with --size WIDTHxHEIGHT,
                             --record-fps N, --record-frames N and optionally --record-audio.
  --profile-output FILE      Capture the first frames and write them to FILE as JSON. Needs --project.
  --profile-frames N         Capture at most N frames, from 1 to 36000. The default is 3600.`;

bool parsePlayerOptions(bool development = false)(const string[] arguments, out PlayerOptions options, out string error)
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

        static if (development)
        {
            if (argument == "--precooked-root")
            {
                if (++index >= arguments.length || !arguments[index].length)
                {
                    error = "--precooked-root needs a cooked build directory.";
                    return false;
                }
                options.precookedRoot = arguments[index];
                options.noLiveReload = true;
                continue;
            }
            if (argument == "--domain" || argument == "--interface")
            {
                if (options.runDomain.length || options.runInterface.length ||
                    ++index >= arguments.length || !arguments[index].length || arguments[index][0] == '-')
                {
                    error = "Choose exactly one non-empty --domain ID or --interface ID for a playtest.";
                    return false;
                }
                if (argument == "--domain")
                    options.runDomain = arguments[index];
                else
                    options.runInterface = arguments[index];
                continue;
            }
            if (argument == "--designer-overlay")
            {
                options.designerOverlay = true;
                continue;
            }
            if (argument == "--designer-link")
            {
                options.designerLink = true;
                continue;
            }
            if (argument == "--record-audio")
            {
                options.movie.audio = true;
                continue;
            }
            if (argument == "--record" || argument == "--record-fps" || argument == "--record-frames")
            {
                if (++index >= arguments.length || !arguments[index].length)
                {
                    error = argument ~ " requires a value.";
                    return false;
                }
                try
                {
                    if (argument == "--record") options.movie.destination = arguments[index];
                    else
                    {
                        auto n = arguments[index].to!uint;
                        if (!n) { error = argument ~ " must be positive."; return false; }
                        if (argument == "--record-fps") options.movie.fps = n;
                        else options.movie.count = n;
                    }
                }
                catch (ConvException) { error = "Invalid number for " ~ argument; return false; }
                continue;
            }
            if (argument == "--profile-output" || argument == "--profile-frames")
            {
                if (++index >= arguments.length || !arguments[index].length || arguments[index][0] == '-')
                {
                    error = "Option '" ~ argument ~ "' requires a value.";
                    return false;
                }
                if (argument == "--profile-output")
                    options.profileOutput = arguments[index];
                else if (!parseProfileFrames(arguments[index], options.profileFrames))
                {
                    error = "--profile-frames must be a number from 1 to 36000.";
                    return false;
                }
                continue;
            }
        }
        if (!applicationValueOptions.canFind(argument) && !remoteAuthorityValueOptions.canFind(argument) &&
            !playerValueOptions.canFind(argument))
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

        if (applicationValueOptions.canFind(argument) || remoteAuthorityValueOptions.canFind(argument))
        {
            if (!parseApplicationValue(argument, value, options.application, error))
            {
                return false;
            }
            continue;
        }

        try
        {
            switch (argument)
            {
            case "--resources":
            {
                if (value.length == 0)
                {
                    error = "--resources requires a directory.";
                    return false;
                }
                options.resourceRoot = value;
                break;
            }
            case "--size":
            {
                auto parts = value.findSplit("x");
                if (parts[1].length == 0)
                {
                    error = "--size must look like 1280x720.";
                    return false;
                }
                options.sizeGiven = true;
                options.width = parts[0].to!uint;
                options.height = parts[2].to!uint;
                if (options.width == 0 || options.height == 0)
                {
                    error = "--size dimensions must be greater than zero.";
                    return false;
                }
                break;
            }
            case "--project":
            {
                if (value.length == 0)
                {
                    error = "--project requires a development project directory.";
                    return false;
                }
                options.projectPath = value;
                break;
            }
            case "--live-reload-interval-ms":
            {
                options.liveReloadIntervalMs = value.to!ulong;
                options.hasLiveReloadInterval = true;
                break;
            }
            case "--build-dir":
            {
                if (value.length == 0)
                {
                    error = "--build-dir requires a directory path.";
                    return false;
                }
                options.buildDirOverride = value;
                break;
            }
            case "--game-db-name":
            {
                if (value.length == 0)
                {
                    error = "--game-db-name requires a database identifier.";
                    return false;
                }
                options.gameDatabaseNameOverride = value;
                break;
            }
            default:
                assert(0);
            }
        }
        catch (ConvException)
        {
            error = "Option '" ~ argument ~ "' has an invalid value '" ~ value ~ "'.";
            return false;
        }
    }
    static if (development)
    {
        if (!options.showHelp)
        {
            if (options.movie != MovieOptions.init)
            {
                options.movie.width = options.width;
                options.movie.height = options.height;
                if (!options.projectPath.length) error = "Recording requires --project.";
                else if (options.headless) error = "Recording requires windowed rendering. Remove --headless.";
                else if (options.frames) error = "Choose --record-frames instead of a runtime --frames limit.";
                else if (!options.sizeGiven) error = "Specify --size WIDTHxHEIGHT for recording.";
                else error = options.movie.problem();
                if (error.length) return false;
            }
            const bool tools = options.designerOverlay || options.designerLink || options.profileOutput.length != 0;
            if (tools && !options.projectPath.length)
                error = "--designer-overlay and --profile-output require --project.";
            else if (options.designerOverlay && options.headless)
                error = "--designer-overlay needs the game's window. Remove --headless, or capture without a window " ~
                    "with --profile-output.";
            else if (options.designerLink && !options.designerOverlay)
                error = "--designer-link requires --designer-overlay.";
            else if (options.profileFrames != 0 && !options.profileOutput.length)
                error = "--profile-frames requires --profile-output.";
            if (error.length)
                return false;
        }
        if (!options.showHelp && (options.runDomain.length || options.runInterface.length))
        {
            if (!options.projectPath.length || options.gamePath.length || options.contentRoot.length)
                error = "A playtest requires --project and cannot use --game or --content-root.";
            else if (options.newGame || options.continueGame || options.loadSaves.length)
                error = "Choose either a playtest or --new-game, --continue-game or --load-save.";
            else if (options.headless && options.runInterface.length)
                error = "An interface playtest needs a window. Remove --headless.";
            else if (options.remote.requested() || !options.localAuthority)
                error = "A playtest requires local authority.";
            if (error.length)
                return false;
            if (options.runInterface.length && !options.capabilities.canFind(uiCapability))
                options.capabilities ~= uiCapability;
        }
    }
    return options.showHelp || finalizeNetworkOptions(options.application, error);
}

/// Reads the frame limit of a capture.
bool parseProfileFrames(string text, out uint frames)
{
    try
        frames = text.to!uint;
    catch (ConvException)
        return false;
    return frames >= 1 && frames <= 36_000;
}
