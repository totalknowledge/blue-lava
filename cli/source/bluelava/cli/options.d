// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.cli.options;

import std.algorithm.searching : canFind, findSplit;
import std.conv : ConvException, to;
import std.string : toLower;
import std.typecons : Nullable;

enum CliCommand
{
    help,
    version_,
    new_,
    info,
    run,
    build,
    package_,
    cook,
    validate,
    extract,
    importCatalog,
    reimport,
    clean,
}

struct CliOptions
{
    CliCommand command = CliCommand.help;
    string helpTopic;
    bool showHelp;
    string projectPath = ".";
    bool hasProjectPath;
    string projectTitle;
    string catalogFile;
    string locale;
    string modelResource;
    string modelSource;
    string outputDir;
    string buildDir;
    string executableName;
    string gameDatabaseName;
    string[string] expansionDatabaseNames;
    string[string] modDatabaseNames;
    bool headless;
    bool multiplayer;
    bool designerGroup;
    string launchConfig;
    Nullable!bool includeReadme;
    bool force;
    bool devTrust;
    bool noScriptBuild;
    bool cleanBuildOnly;
    bool cleanBundleOnly;
    string resourcesDir;
    string playerBinaryOverride;
    string[] scriptSdks;
    string[string] scriptRuntimes;
    string[] playerArgs;
    string[] packageFormats;
    string preset;
    bool allPresets;
    string[] selectedContent;
    string packageOutputDir;
    string[] toolPaths;
    bool packageWithoutBuild;
}

enum globalUsage = `Usage: bluelavacli <command> [project] [options]

Commands:
  new <path>          Scaffold a new Blue Lava authoring project directory.
  info [project]      Inspect the project and host environment toolchains and SDKs.
  run [project]       Incrementally cook and launch the development Player with live updates.
  build [project]     Cook and assemble a self-contained redistributable production bundle.
  package [project]   Build the project and make Linux or Windows packages from it.
  cook [project]      Cook a development project into Wardrobe databases.
  extract [project]   Update asset/localization.json from UI labels.
  import-catalog [project] --catalog FILE  Install a translated catalog.
  reimport <project> <resource> [source]  Refresh a 3D model and its dependencies in place.
  validate [project]  Validate project configuration, manifests, packages, and authored definitions.
  clean [project]     Remove generated build and bundle artifacts without touching source or saves.
  version             Print bluelavacli and Blue Lava engine version information.
  help [command]      Show global help or detailed help for one command.

Run 'bluelavacli help <command>' for command-specific options.`;

string commandUsage(string topic)
{
    switch (topic.toLower())
    {
        case "new":
            return `Usage: bluelavacli new <path> [options]

Scaffolds a clean Blue Lava authoring project with project.json, standard
project/game/ category directories, manifest.json, configuration defaults,
and starter scene, prefab, UI, and JavaScript gameplay files.

Options:
  --title TITLE                 Display name for the project (default: folder name).
  --help, -h                    Show this help.`;

        case "info":
            return `Usage: bluelavacli info [project] [options]

Inspects the optional project directory (or current directory if it contains a
project) and reports host environment details: D compiler (informational only),
Sulfur SDK libraries and headers, Wardrobe bindings, Vulkan driver and AV1
support, and Android/Windows cross-compilation toolchains.

Exits non-zero only if required runtime SDKs (Sulfur or Wardrobe) are missing
or an explicitly specified project path is invalid.

Options:
  --help, -h                    Show this help.`;

        case "run":
            return `Usage: bluelavacli run [project] [options] [-- <player-args>...]

Incrementally cooks the development project and launches the development Player
with live development updates enabled.

Options:
  --multiplayer                 Start two clients or use BLUELAVA_LAUNCH_CONFIG. Ctrl+C stops all.
  --launch-config FILE          Run a local multiplayer JSON profile (players, instances, authority).
  --locale TAG                  Preview a locale or pseudo without saving preferences.
  --headless                    Launch the headless development Player.
  --force                       Force a full recook before launching.
  --build-dir PATH              Override the cooked output directory.
  --game-db-name NAME           Override the base game Wardrobe database name.
  --expansion-db ID=NAME        Override an expansion's Wardrobe database name. Repeatable.
  --mod-db ID=NAME              Override a mod's Wardrobe database name. Repeatable.
  --player-binary PATH          Use an explicit development Player executable.
  --script-sdk PATH             Find script languages in this language package or Sulfur SDK. Repeatable.
  --dev-trust                   Authorize the project's script build and trust cooked dev packages.
  --no-script-build             Use the scripts as already built, without running the script build.
  --live-reload-interval-ms MS  Poll interval in milliseconds (0 = every tick).
  --no-live-reload              Disable runtime live recooking and reload.
  --frames N                    Stop after N runtime ticks.
  --resources PATH              Override built-in resources directory (builtin://).
  --size WIDTHxHEIGHT           Set window size in logical pixels.
  --capability ID               Request an additional capability. Repeatable.
  --provider CAPABILITY=ID      Select module ID for CAPABILITY. Repeatable.
  --manifest ID                 Select a specific manifest identifier.
  --domain ID                   Playtest one startup domain for this run only.
  --interface ID                Open a UI screen for this run only. Use its UI definition ID.
                                Choose one target. Save restoration and --new-game cannot be combined with it.
  --designer-overlay            Show live instances, script breakpoints and frame times in the game's
                                window. F10 hides and shows them. Needs a window.
  --record FILE                 Record gameplay to a new .webm file. Requires a graphical Player.
  --record-fps N                Fixed movie rate (1–120). Use --size WIDTHxHEIGHT for the resolution.
  --record-frames N             Finish after this many rendered movie frames.
  --record-audio                Include the game mix at 48 kHz.
  --profile-output FILE         Capture the first frames of the run and write them to FILE as JSON.
  --profile-frames N            Capture at most N frames, from 1 to 36000 (default 3600).
  --user-config PATH            Load user preferences from Wardrobe database PATH.
  --save-store ID=PATH          Mount writable Wardrobe persistence store. Repeatable.
  --load-save SCOPE=SAVE        Restore SAVE for persistence scope SCOPE. Repeatable.
  --continue-game               Restore the latest applicable saved game.
  --new-game                    Start a new game without restoring saved state.
  --no-local-authority          Disable local authoritative persistence.
  --module PATH                 Load a native module from PATH. Repeatable.
  --mod-dir PATH                Additional cooked mod directory. Repeatable.
  --expansion ID                Enable expansion ID. Repeatable.
  --disable-expansion ID        Disable expansion ID. Repeatable.
  --mod ID                      Enable mod ID. Repeatable.
  --disable-mod ID              Disable mod ID. Repeatable.
  --mod-order ID1,ID2,...       Preferred content package activation order.
  --publisher-key HEX           64-character hex Ed25519 publisher public key.
  --allow-mod ID                Authorize public mod ID. Repeatable.
  --deny-mod ID                 Deny public mod ID. Repeatable.
  --no-scripts                  Disable gameplay and document scripts.
  --help, -h                    Show this help.`;

        case "build":
            return `Usage: bluelavacli build [project] [options]

Cooks the project and assembles a self-contained redistributable production bundle
containing the production Player executable, required runtime libraries, cooked
Wardrobe databases, built-in resources, optional README.md, and license notices.

Options:
  -o, --output PATH             Output directory for the assembled bundle.
  --build-dir PATH              Intermediate cooking directory.
  --executable-name NAME        Filename for the bundled Player executable.
  --game-db-name NAME           Override the base game Wardrobe database name.
  --expansion-db ID=NAME        Override an expansion's Wardrobe database name. Repeatable.
  --mod-db ID=NAME              Override a mod's Wardrobe database name. Repeatable.
  --headless                    Bundle the headless production Player and headless libraries.
  --include-readme              Include the project README.md if present (default).
  --no-readme                   Omit README.md. Both flags override project.json.
  --dev-trust                   Authorize the trusted project's script build.
  --force                       Force a full recook before assembling the bundle.
  --resources PATH              Override built-in resources directory to bundle.
  --player-binary PATH          Use an explicit production Player executable.
  --script-sdk PATH             Find script languages in this language package or Sulfur SDK. Repeatable.
  --script-runtime LANG=PATH    Bundle the java or python runtime installed at PATH. Repeatable.
  --help, -h                    Show this help.

The bundle includes only the script languages selected on Designer's Script page.
Without --script-runtime, Java and Python games use the runtime on the player's system.`;

        case "package":
            return `Usage: bluelavacli package [project] [options]

Builds the project, then packages the bundle for players. Linux formats are made on
Linux and Windows formats on Windows. Package details come from the game manifest and
from "packaging" in project.json, which Designer's Package dialog edits.

Formats and the tools they need:
  deb        dpkg-deb or nfpm        msix  makeappx (Windows SDK)
  rpm        rpmbuild or nfpm        msi   wix (WiX Toolset)
  tar.gz     tar and gzip            exe   iscc (Inno Setup) or makensis (NSIS)
  tar.xz     tar and xz              zip   none
  appimage   appimagetool

Options:
  --preset NAME                 Export a named preset from packaging.presets.
  --all-presets                 Export every preset for this host after checking all outputs.
  --format NAME                 Package format to make. Repeatable. Defaults to the saved formats.
  -o, --output PATH             Folder for finished packages (default: the saved folder, or dist).
  --bundle PATH                 Bundle folder to build and package (default: the project's bundle folder).
  --tool-path PATH              Look for packaging tools in this folder first. Repeatable.
  --no-build                    Package the existing bundle, unless it is out of date.
  --help, -h                    Show this help.

Accepts the 'build' options too, except --executable-name.`;

        case "cook":
            return `Usage: bluelavacli cook [project] [options]

Incrementally cooks editable project sources into Wardrobe databases.

Options:
  -o, --output PATH             Override the cooked build output directory.
  --build-dir PATH              Override the cooked build output directory.
  --game-db-name NAME           Override the base game Wardrobe database name.
  --expansion-db ID=NAME        Override an expansion's Wardrobe database name. Repeatable.
  --mod-db ID=NAME              Override a mod's Wardrobe database name. Repeatable.
  --force                       Force a full recook of all packages.
  --dev-trust                   Authorize the trusted project's script build.
  --help, -h                    Show this help.`;

        case "extract":
            return "Usage: bluelavacli extract [project]";
        case "import-catalog":
            return "Usage: bluelavacli import-catalog [project] --catalog FILE";
        case "reimport":
            return `Usage: bluelavacli reimport <project> <@scene:path> [source]

Refresh an existing scene and its dependencies using saved import settings.
Supply the original model file once to link an existing copy or change its source.
Paths are relative to the current directory. Use . for the current project.

  bluelavacli reimport . @scene:models/hero.glb ../art/hero.glb
  bluelavacli reimport . @scene:models/hero.glb`;

        case "validate":
            return `Usage: bluelavacli validate [project] [options]

Validates project.json, manifests, content package dependencies/conflicts, all authored
JSON definitions, and all scenes in scene/ without writing any cooked artifacts.

Options:
  --game-db-name NAME           Validate with an overridden base game database name.
  --expansion-db ID=NAME        Validate with an overridden expansion database name.
  --mod-db ID=NAME              Validate with an overridden mod database name.
  --help, -h                    Show this help.`;

        case "clean":
            return `Usage: bluelavacli clean [project] [options]

Removes generated build and bundle directories only. Never deletes editable source
content, saved games, or user preferences.

Options:
  --build-dir PATH              Explicit build directory to remove.
  -o, --output PATH             Explicit bundle directory to remove.
  --build-only                  Remove only the cooked build directory.
  --bundle-only                 Remove only the assembled bundle directory.
  --help, -h                    Show this help.`;

        case "version":
            return `Usage: bluelavacli version

Prints the bluelavacli and Blue Lava engine version.`;

        case "help":
            return globalUsage;

        default:
            return globalUsage;
    }
}

/// Why `--designer-overlay` cannot run in the headless Player.
enum overlayNeedsWindow = "The Designer overlay needs the game's window. Remove --headless, or capture without a " ~
    "window with --profile-output.";

private bool isPlayerBoolFlag(string arg)
{
    return arg == "--record-audio" || arg == "--no-live-reload" || arg == "--designer-overlay" || arg == "--designer-link" ||
        arg == "--new-game" || arg == "--continue-game" || arg == "--no-local-authority" || arg == "--no-scripts";
}

private bool isPlayerValueFlag(string arg)
{
    return arg == "--record" || arg == "--record-fps" || arg == "--record-frames" ||
        arg == "--frames" || arg == "--size" || arg == "--capability" || arg == "--provider" ||
        arg == "--domain" || arg == "--interface" || arg == "--profile-output" || arg == "--profile-frames" ||
        arg == "--manifest" || arg == "--user-config" || arg == "--save-store" ||
        arg == "--load-save" || arg == "--module" || arg == "--mod-dir" ||
        arg == "--expansion" || arg == "--disable-expansion" || arg == "--mod" ||
        arg == "--disable-mod" || arg == "--mod-order" || arg == "--publisher-key" ||
        arg == "--allow-mod" || arg == "--deny-mod" || arg == "--live-reload-interval-ms" ||
        arg == "--network-listen" || arg == "--network-connect" || arg == "--network-path" ||
        arg == "--network-certificate" || arg == "--network-private-key" || arg == "--network-ca";
}

private bool parseKeyValue(string raw, string flagName, out string key, out string val, out string error)
{
    auto parts = raw.findSplit("=");
    if (parts[0].length == 0 || parts[1].length == 0 || parts[2].length == 0)
    {
        error = flagName ~ " must have the form ID=NAME.";
        return false;
    }
    key = parts[0];
    val = parts[2];
    error = null;
    return true;
}

bool parseCliOptions(const string[] arguments, out CliOptions options, out string error)
{
    options = CliOptions.init;
    if (arguments.length == 0)
    {
        options.command = CliCommand.help;
        options.showHelp = true;
        return true;
    }

    string first = arguments[0];
    if (first == "--help" || first == "-h")
    {
        options.command = CliCommand.help;
        options.showHelp = true;
        return true;
    }
    if (first == "--version" || first == "-v" || first == "version")
    {
        if (arguments.length > 1 && (arguments[1] == "--help" || arguments[1] == "-h"))
        {
            options.command = CliCommand.help;
            options.helpTopic = "version";
            options.showHelp = true;
            return true;
        }
        if (arguments.length > 1)
        {
            error = "Command 'version' does not accept arguments.";
            return false;
        }
        options.command = CliCommand.version_;
        return true;
    }
    if (first == "help")
    {
        options.command = CliCommand.help;
        options.showHelp = true;
        if (arguments.length >= 2)
        {
            options.helpTopic = arguments[1];
        }
        return true;
    }

    switch (first)
    {
        case "new": options.command = CliCommand.new_; break;
        case "info": options.command = CliCommand.info; break;
        case "run": options.command = CliCommand.run; break;
        case "build": options.command = CliCommand.build; break;
        case "package": options.command = CliCommand.package_; break;
        case "cook": options.command = CliCommand.cook; break;
        case "extract": options.command = CliCommand.extract; break;
        case "import-catalog": options.command = CliCommand.importCatalog; break;
        case "reimport": options.command = CliCommand.reimport; break;
        case "validate": options.command = CliCommand.validate; break;
        case "clean": options.command = CliCommand.clean; break;
        default:
            error = "Unknown command '" ~ first ~ "'. Run 'bluelavacli help' for usage.";
            return false;
    }

    bool buildsBundle = options.command == CliCommand.build || options.command == CliCommand.package_;
    bool passthrough = false;
    string playtest;
    bool otherStartup;
    for (size_t i = 1; i < arguments.length; ++i)
    {
        string arg = arguments[i];
        if (passthrough)
        {
            options.playerArgs ~= arg;
            continue;
        }
        if (arg == "--" && options.command == CliCommand.run)
        {
            passthrough = true;
            continue;
        }
        if (arg == "--help" || arg == "-h")
        {
            options.showHelp = true;
            options.helpTopic = first;
            return true;
        }

        if (options.command == CliCommand.reimport)
        {
            if (!arg.length || arg[0] == '-' || options.modelSource.length)
            {
                error = "Expected reimport <project> <@scene:path> [source].";
                return false;
            }
            if (!options.hasProjectPath)
            {
                options.projectPath = arg;
                options.hasProjectPath = true;
            }
            else if (!options.modelResource.length)
            {
                options.modelResource = arg;
            }
            else
            {
                options.modelSource = arg;
            }
            continue;
        }

        // Positional project path (first non-flag argument).
        if (arg.length == 0 || arg[0] != '-')
        {
            if (options.hasProjectPath)
            {
                error = "Unexpected extra positional argument '" ~ arg ~ "'.";
                return false;
            }
            options.projectPath = arg;
            options.hasProjectPath = true;
            continue;
        }

        if ((arg == "--locale" && options.command == CliCommand.run) ||
            (arg == "--catalog" && options.command == CliCommand.importCatalog))
        {
            if (++i >= arguments.length || !arguments[i].length)
            {
                error = "Missing value for " ~ arg;
                return false;
            }
            if (arg == "--locale") options.locale = arguments[i];
            else options.catalogFile = arguments[i];
            continue;
        }

        if (arg == "--no-build")
        {
            if (options.command != CliCommand.package_)
            {
                error = "--no-build is only valid for 'package'.";
                return false;
            }
            options.packageWithoutBuild = true;
            continue;
        }
        if (arg == "--include-readme" || arg == "--no-readme")
        {
            if (!buildsBundle)
            {
                error = arg ~ " is only valid for 'build' and 'package'.";
                return false;
            }
            bool include = arg == "--include-readme";
            if (!options.includeReadme.isNull && options.includeReadme.get != include)
            {
                error = "--include-readme and --no-readme cannot be combined.";
                return false;
            }
            options.includeReadme = include;
            continue;
        }
        if (arg == "--headless")
        {
            if (options.command != CliCommand.run && !buildsBundle)
            {
                error = "--headless is only valid for 'run', 'build', and 'package'.";
                return false;
            }
            options.headless = true;
            continue;
        }
        if (arg == "--force")
        {
            if (options.command != CliCommand.run && !buildsBundle && options.command != CliCommand.cook)
            {
                error = "--force is only valid for 'run', 'build', 'package', and 'cook'.";
                return false;
            }
            options.force = true;
            continue;
        }
        if (arg == "--dev-trust")
        {
            if (options.command != CliCommand.run && !buildsBundle && options.command != CliCommand.cook)
            {
                error = "--dev-trust is only valid for 'run', 'build', 'package', and 'cook'.";
                return false;
            }
            options.devTrust = true;
            if (options.command == CliCommand.run)
            {
                options.playerArgs ~= arg;
            }
            continue;
        }
        if (arg == "--no-script-build")
        {
            if (options.command != CliCommand.run)
            {
                error = "--no-script-build is only valid for 'run'.";
                return false;
            }
            options.noScriptBuild = true;
            continue;
        }
        if (arg == "--build-only")
        {
            if (options.command != CliCommand.clean)
            {
                error = "--build-only is only valid for 'clean'.";
                return false;
            }
            options.cleanBuildOnly = true;
            continue;
        }
        if (arg == "--bundle-only")
        {
            if (options.command != CliCommand.clean)
            {
                error = "--bundle-only is only valid for 'clean'.";
                return false;
            }
            options.cleanBundleOnly = true;
            continue;
        }
        if (options.command == CliCommand.run && isPlayerBoolFlag(arg))
        {
            if (arg == "--new-game" || arg == "--continue-game" || arg == "--no-local-authority")
                otherStartup = true;
            options.playerArgs ~= arg;
            continue;
        }

        if (arg == "--preset" || arg == "--all-presets")
        {
            if (options.command != CliCommand.package_ || options.preset.length || options.allPresets)
            {
                error = "Choose one --preset NAME or --all-presets for package.";
                return false;
            }
            if (arg == "--all-presets") options.allPresets = true;
            else if (++i >= arguments.length || !arguments[i].length || arguments[i][0] == '-')
            {
                error = "--preset requires a name.";
                return false;
            }
            else options.preset = arguments[i];
            continue;
        }

        if (options.command == CliCommand.run &&
            (arg == "--multiplayer" || arg == "--designer-multiplayer" || arg == "--launch-config"))
        {
            options.multiplayer = true;
            if (arg == "--designer-multiplayer")
                options.designerGroup = true;
            if (arg == "--launch-config")
            {
                if (++i >= arguments.length || !arguments[i].length || options.launchConfig.length)
                {
                    error = "Specify one --launch-config FILE.";
                    return false;
                }
                options.launchConfig = arguments[i];
            }
            continue;
        }

        // Flags taking a value.
        bool isCliValueFlag = (arg == "-o" || arg == "--output" || arg == "--build-dir" ||
            arg == "--title" || arg == "--executable-name" || arg == "--game-db-name" ||
            arg == "--expansion-db" || arg == "--mod-db" ||
            arg == "--resources" || arg == "--player-binary" ||
            arg == "--script-sdk" || arg == "--script-runtime" ||
            arg == "--format" || arg == "--bundle" || arg == "--tool-path");
        bool isForwardedPlayerValue = (options.command == CliCommand.run && isPlayerValueFlag(arg));

        if (!isCliValueFlag && !isForwardedPlayerValue)
        {
            error = "Unknown option '" ~ arg ~ "' for command '" ~ first ~ "'.";
            return false;
        }
        if (i + 1 >= arguments.length)
        {
            error = "Option '" ~ arg ~ "' requires a value.";
            return false;
        }
        string val = arguments[++i];

        if (isForwardedPlayerValue)
        {
            if (arg == "--load-save")
                otherStartup = true;
            if (arg == "--domain" || arg == "--interface")
            {
                if (playtest.length || !val.length || val[0] == '-')
                {
                    error = "Choose exactly one non-empty --domain ID or --interface ID for a playtest.";
                    return false;
                }
                playtest = arg;
            }
            options.playerArgs ~= arg;
            options.playerArgs ~= val;
            continue;
        }

        if (arg == "--title")
        {
            if (options.command != CliCommand.new_)
            {
                error = "--title is only valid for 'new'.";
                return false;
            }
            if (val.length == 0)
            {
                error = "--title requires a non-empty name.";
                return false;
            }
            options.projectTitle = val;
        }
        else if (arg == "--format" || arg == "--bundle" || arg == "--tool-path")
        {
            if (options.command != CliCommand.package_)
            {
                error = arg ~ " is only valid for 'package'.";
                return false;
            }
            if (val.length == 0)
            {
                error = arg ~ " requires a value.";
                return false;
            }
            if (arg == "--format")
            {
                options.packageFormats ~= val;
            }
            else if (arg == "--bundle")
            {
                options.outputDir = val;
            }
            else
            {
                options.toolPaths ~= val;
            }
        }
        else if (arg == "-o" || arg == "--output")
        {
            if (!buildsBundle && options.command != CliCommand.cook && options.command != CliCommand.clean)
            {
                error = arg ~ " is only valid for 'build', 'package', 'cook', and 'clean'.";
                return false;
            }
            if (val.length == 0)
            {
                error = arg ~ " requires a non-empty path.";
                return false;
            }
            if (options.command == CliCommand.package_)
            {
                options.packageOutputDir = val;
            }
            else
            {
                options.outputDir = val;
            }
        }
        else if (arg == "--build-dir")
        {
            if (options.command == CliCommand.validate)
            {
                error = "--build-dir is not applicable to 'validate'.";
                return false;
            }
            if (val.length == 0)
            {
                error = "--build-dir requires a non-empty path.";
                return false;
            }
            options.buildDir = val;
        }
        else if (arg == "--executable-name")
        {
            if (options.command != CliCommand.build)
            {
                error = "--executable-name is only valid for 'build'.";
                return false;
            }
            if (val.length == 0)
            {
                error = "--executable-name requires a non-empty filename.";
                return false;
            }
            options.executableName = val;
        }
        else if (arg == "--game-db-name")
        {
            if (options.command == CliCommand.clean)
            {
                error = "--game-db-name is not applicable to 'clean'.";
                return false;
            }
            if (val.length == 0)
            {
                error = "--game-db-name requires a non-empty identifier.";
                return false;
            }
            options.gameDatabaseName = val;
        }
        else if (arg == "--expansion-db")
        {
            if (options.command == CliCommand.clean)
            {
                error = "--expansion-db is not applicable to 'clean'.";
                return false;
            }
            string k, v;
            if (!parseKeyValue(val, "--expansion-db", k, v, error))
            {
                return false;
            }
            options.expansionDatabaseNames[k] = v;
        }
        else if (arg == "--mod-db")
        {
            if (options.command == CliCommand.clean)
            {
                error = "--mod-db is not applicable to 'clean'.";
                return false;
            }
            string k, v;
            if (!parseKeyValue(val, "--mod-db", k, v, error))
            {
                return false;
            }
            options.modDatabaseNames[k] = v;
        }
        else if (arg == "--resources")
        {
            if (options.command != CliCommand.run && !buildsBundle)
            {
                error = "--resources is only valid for 'run', 'build', and 'package'.";
                return false;
            }
            if (val.length == 0)
            {
                error = "--resources requires a directory path.";
                return false;
            }
            options.resourcesDir = val;
        }
        else if (arg == "--player-binary")
        {
            if (options.command != CliCommand.run && !buildsBundle)
            {
                error = "--player-binary is only valid for 'run', 'build', and 'package'.";
                return false;
            }
            if (val.length == 0)
            {
                error = "--player-binary requires a path.";
                return false;
            }
            options.playerBinaryOverride = val;
        }
        else if (arg == "--script-sdk")
        {
            if (options.command != CliCommand.run && !buildsBundle)
            {
                error = "--script-sdk is only valid for 'run', 'build', and 'package'.";
                return false;
            }
            if (val.length == 0)
            {
                error = "--script-sdk requires a directory path.";
                return false;
            }
            options.scriptSdks ~= val;
        }
        else if (arg == "--script-runtime")
        {
            if (!buildsBundle)
            {
                error = "--script-runtime is only valid for 'build' and 'package'.";
                return false;
            }
            string language, home;
            if (!parseKeyValue(val, "--script-runtime", language, home, error))
            {
                return false;
            }
            if (language != "java" && language != "python")
            {
                error = "--script-runtime supports java and python, not '" ~ language ~ "'.";
                return false;
            }
            options.scriptRuntimes[language] = home;
        }
    }

    if (options.command == CliCommand.reimport && !options.modelResource.length)
    {
        error = "Expected reimport <project> <@scene:path> [source].";
        return false;
    }
    if (options.command == CliCommand.new_ && !options.hasProjectPath)
    {
        error = "Command 'new' requires a target project name or path.";
        return false;
    }

    if (playtest.length && otherStartup)
    {
        error = "A playtest needs local authority and cannot use --new-game, --continue-game or --load-save.";
        return false;
    }
    if (playtest == "--interface" && options.headless)
    {
        error = "An interface playtest needs a window. Remove --headless.";
        return false;
    }

    if (options.headless && options.playerArgs.canFind("--record"))
    {
        error = "Recording requires windowed rendering. Remove --headless.";
        return false;
    }

    if (options.headless && options.playerArgs.canFind("--designer-overlay"))
    {
        error = overlayNeedsWindow;
        return false;
    }

    if (options.cleanBuildOnly && options.cleanBundleOnly)
    {
        error = "--build-only and --bundle-only cannot be combined.";
        return false;
    }

    error = null;
    return true;
}
