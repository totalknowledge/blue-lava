// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.application.options;

import std.algorithm.searching : findSplit;
import std.conv : ConvException, to;

struct PlayerSaveSelection
{
    string scopeIdentifier;
    string saveIdentifier;
}

struct ApplicationOptions
{
    ulong frames;
    string[] capabilities;
    string[string] providers;
    string gamePath;
    string contentRoot;
    string[] modDirs;
    string[] enabledExpansions;
    string[] disabledExpansions;
    string[] enabledMods;
    string[] disabledMods;
    string[] activationOrder;
    string[] publisherKeysHex;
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

enum applicationValueOptions = ["--frames", "--capability", "--provider", "--game", "--content-root",
    "--mod-dir", "--expansion", "--disable-expansion", "--mod", "--disable-mod", "--mod-order",
    "--publisher-key", "--manifest", "--user-config", "--save-store", "--load-save", "--module",
    "--allow-mod", "--deny-mod"];

bool parseApplicationValue(string argument, string value, ref ApplicationOptions options, out string error)
{
    try
    {
        switch (argument)
        {
        case "--frames":
        {
            options.frames = value.to!ulong;
            if (options.frames == 0)
            {
                error = "--frames must be greater than zero.";
                return false;
            }
            break;
        }
        case "--capability":
        {
            if (value.length == 0)
            {
                error = "--capability requires an identifier.";
                return false;
            }
            options.capabilities ~= value;
            break;
        }
        case "--provider":
        {
            auto parts = value.findSplit("=");
            if (parts[0].length == 0 || parts[1].length == 0 || parts[2].length == 0)
            {
                error = "--provider must look like bluelava.window=bluelava.window.sulfur.";
                return false;
            }
            options.providers[parts[0]] = parts[2];
            break;
        }
        case "--game":
            options.gamePath = value;
            break;
        case "--content-root":
        {
            if (value.length == 0)
            {
                error = "--content-root requires a directory path.";
                return false;
            }
            options.contentRoot = value;
            break;
        }
        case "--mod-dir":
        {
            if (value.length == 0)
            {
                error = "--mod-dir requires a directory path.";
                return false;
            }
            options.modDirs ~= value;
            break;
        }
        case "--expansion":
            options.enabledExpansions ~= value;
            break;
        case "--disable-expansion":
            options.disabledExpansions ~= value;
            break;
        case "--mod":
            options.enabledMods ~= value;
            break;
        case "--disable-mod":
            options.disabledMods ~= value;
            break;
        case "--mod-order":
        {
            import std.array : split;
            foreach (part; value.split(","))
            {
                if (part.length != 0)
                {
                    options.activationOrder ~= part;
                }
            }
            break;
        }
        case "--publisher-key":
        {
            if (value.length != 64)
            {
                error = "--publisher-key must be a 64-character hex Ed25519 public key.";
                return false;
            }
            options.publisherKeysHex ~= value;
            break;
        }
        case "--manifest":
            options.manifestIdentifier = value;
            break;
        case "--user-config":
            options.userConfigPath = value;
            break;
        case "--save-store":
        {
            auto parts = value.findSplit("=");
            if (parts[0].length == 0 || parts[1].length == 0 || parts[2].length == 0)
            {
                error = "--save-store must look like saves=/path/to/saves.wdb.";
                return false;
            }
            options.saveStores[parts[0]] = parts[2];
            break;
        }
        case "--load-save":
        {
            auto parts = value.findSplit("=");
            if (parts[0].length == 0 || parts[1].length == 0 || parts[2].length == 0)
            {
                error = "--load-save must look like world=slot-1.";
                return false;
            }
            options.loadSaves ~= PlayerSaveSelection(parts[0], parts[2]);
            break;
        }
        case "--module":
            options.modulePaths ~= value;
            break;
        case "--deny-mod":
        case "--allow-mod":
        {
            if (value.length == 0)
            {
                error = argument ~ " requires a mod identifier.";
                return false;
            }
            if (argument == "--allow-mod")
            {
                options.allowedMods ~= value;
            }
            else
            {
                options.deniedMods ~= value;
            }
            break;
        }
        default:
            error = "Unknown option '" ~ argument ~ "'.";
            return false;
        }
    }
    catch (ConvException)
    {
        error = "Option '" ~ argument ~ "' has an invalid value '" ~ value ~ "'.";
        return false;
    }
    return true;
}
