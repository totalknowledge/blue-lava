// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.application.options;

import bluelava.modules.network.api : NetworkHostOptions, NetworkPeer, networkCapability;
import std.algorithm.searching : canFind, findSplit;
import std.conv : ConvException, to;
import std.string : lastIndexOf;

struct PlayerSaveSelection
{
    string scopeIdentifier;
    string saveIdentifier;
}

/// How a Player reaches a remote authority (`--connect`). The credential comes from the command
/// line and the user's own credential file, never from game content.
struct RemoteAuthorityOptions
{
    NetworkPeer peer;
    string credentialScheme = "token";
    string principal;
    string credentialFile;
    string displayName;

    bool requested() const
    {
        return peer.host.length != 0;
    }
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
    NetworkHostOptions network;
    RemoteAuthorityOptions remote;
}

enum networkValueOptions = ["--network-listen", "--network-connect", "--network-path",
    "--network-certificate", "--network-private-key", "--network-ca"];

enum networkUsage = `
  --network-listen HOST:PORT   Listen for WebTransport, using the supplied TLS certificate and key.
  --network-connect HOST:PORT  Authorize scripts to connect to this WebTransport peer.
  --network-path PATH          WebTransport route (default /game).
  --network-certificate PATH   TLS certificate for a listening endpoint.
  --network-private-key PATH   TLS private key for a listening endpoint.
  --network-ca PATH            Trusted CA file for outgoing connections.
`;

/// Options for playing against a remote authority. Only the Player accepts them.
enum remoteAuthorityValueOptions = ["--connect", "--principal", "--credential-file", "--credential-scheme",
    "--display-name"];

enum remoteAuthorityUsage = `
  --connect HOST:PORT[/PATH]   Play against the remote authority at HOST:PORT (WebTransport route
                               PATH, default /game) instead of running the game locally.
  --principal ID               Identity presented to the remote authority. Required with --connect.
  --credential-file PATH       File holding the secret for --principal, such as a token.
  --credential-scheme ID       Credential scheme the authority checks (default token).
  --display-name NAME          Name shown to other participants (default the principal).
`;

enum applicationValueOptions = ["--frames", "--capability", "--provider", "--game", "--content-root",
    "--mod-dir", "--expansion", "--disable-expansion", "--mod", "--disable-mod", "--mod-order",
    "--publisher-key", "--manifest", "--user-config", "--save-store", "--load-save", "--module",
    "--allow-mod", "--deny-mod"] ~ networkValueOptions;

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
        case "--network-listen":
            return parseHostPort(value, true, options.network.listener.bindAddress, options.network.listener.port, error);
        case "--network-connect":
            return parseHostPort(value, false, options.network.peer.host, options.network.peer.port, error);
        case "--network-path":
            options.network.peer.path = value;
            break;
        case "--connect":
        {
            import std.string : indexOf;
            string endpoint = value;
            auto slash = value.indexOf('/');
            if (slash > 0)
            {
                endpoint = value[0 .. slash];
                options.remote.peer.path = value[slash .. $];
            }
            return parseHostPort(endpoint, false, options.remote.peer.host, options.remote.peer.port, error);
        }
        case "--principal":
        {
            import bluelava.core.types : validIdentifier;
            if (!validIdentifier(value))
            {
                error = "--principal requires an identifier.";
                return false;
            }
            options.remote.principal = value;
            break;
        }
        case "--credential-file":
            options.remote.credentialFile = value;
            break;
        case "--credential-scheme":
        {
            import bluelava.core.types : validIdentifier;
            if (!validIdentifier(value))
            {
                error = "--credential-scheme requires an identifier.";
                return false;
            }
            options.remote.credentialScheme = value;
            break;
        }
        case "--display-name":
            options.remote.displayName = value;
            break;
        case "--network-certificate":
            options.network.listener.certificateFile = value;
            break;
        case "--network-private-key":
            options.network.listener.privateKeyFile = value;
            break;
        case "--network-ca":
            options.network.clientCaFile = value;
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

private bool parseHostPort(string value, bool allowEphemeral, out string host, out ushort port, out string error)
{
    auto colon = value.lastIndexOf(':');
    if (colon > 0 && colon < value.length - 1)
    {
        host = value[0 .. colon];
        if (host.length > 2 && host[0] == '[' && host[$ - 1] == ']')
        {
            host = host[1 .. $ - 1];
        }
        else if (host.canFind(':') || host.canFind('[') || host.canFind(']'))
        {
            error = "IPv6 endpoints require the form [ADDRESS]:PORT.";
            return false;
        }
        port = value[colon + 1 .. $].to!ushort;
        if (port != 0 || allowEphemeral)
        {
            return true;
        }
    }
    error = "A WebTransport endpoint must have the form HOST:PORT.";
    return false;
}

bool finalizeNetworkOptions(ref ApplicationOptions options, out string error)
{
    auto listener = &options.network.listener;
    bool listening = listener.bindAddress.length != 0;
    bool connecting = options.network.peer.host.length != 0;
    bool remote = options.remote.requested();
    if (listening && (listener.certificateFile.length == 0 || listener.privateKeyFile.length == 0))
    {
        error = "--network-listen requires --network-certificate and --network-private-key.";
        return false;
    }
    if (!listening && (listener.certificateFile.length != 0 || listener.privateKeyFile.length != 0))
    {
        error = "--network-certificate and --network-private-key require --network-listen.";
        return false;
    }
    if (!connecting && !remote && options.network.clientCaFile.length != 0)
    {
        error = "--network-ca requires --network-connect or --connect.";
        return false;
    }
    if (!remote && (options.remote.principal.length != 0 || options.remote.credentialFile.length != 0 ||
        options.remote.displayName.length != 0))
    {
        error = "--principal, --credential-file and --display-name require --connect.";
        return false;
    }
    if (remote)
    {
        auto route = options.remote.peer.path;
        if (route.length == 0 || route.length > 512 || route[0] != '/' ||
            route.canFind!(c => " \r\n\t#".canFind(c)))
        {
            error = "--connect must look like HOST:PORT or HOST:PORT/route.";
            return false;
        }
        if (options.remote.principal.length == 0)
        {
            error = "--connect requires --principal.";
            return false;
        }
        if (options.continueGame || options.newGame || options.loadSaves.length != 0)
        {
            error = "--continue-game, --new-game and --load-save choose local game state; the remote " ~
                "authority decides it with --connect.";
            return false;
        }
        if (!options.capabilities.canFind(networkCapability))
        {
            options.capabilities ~= networkCapability;
        }
    }
    if (listening || connecting)
    {
        auto path = options.network.peer.path;
        if (path.length == 0 || path.length > 512 || path[0] != '/' || path.canFind!(c => " \r\n\t#".canFind(c)))
        {
            error = "--network-path must be a route beginning with '/'.";
            return false;
        }
        if (listening)
        {
            listener.serverPath = path;
        }
        if (!options.capabilities.canFind(networkCapability))
        {
            options.capabilities ~= networkCapability;
        }
    }
    return true;
}
