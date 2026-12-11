// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.admin.commands;

import bluelava.admin.protocol : adminOperationRequiresConfirmation;
import bluelava.core.persistence_model : propBool, propFloat, propMap, propString, propUint;
import bluelava.core.types : PropertyMapEntry, PropertyValue;
import std.conv : ConvException, to;
import std.file : getAttributes, isFile, read;
import std.stdio : write, writeln;
import std.string : indexOf, strip;

struct AdminInvocation
{
    string host;
    ushort port;
    string route = "/admin";
    string principal;
    string credentialFile;
    string caFile;
    bool json;
    bool confirm;
    bool showHelp;
    bool ui;
    bool interactive;
    uint connectTimeoutMs = 5_000;
    uint requestTimeoutMs = 10_000;
    string command;
    string action;
    string[] arguments;
    string helpTopic;
}

enum adminUsage = `bluelava-admin --connect HOST:PORT --principal ID --credential-file PATH --ca-file PATH COMMAND

Commands:
  status
  participant list|inspect ID|disconnect ID [REASON]
  admission status|open|close
  domain list|inspect ID|start ID|pause ID|resume ID|stop ID|time-scale ID VALUE
  session status|new|pause|resume|end|continue
  save list [SCOPE]|inspect SCOPE SAVE|create SCOPE SAVE|restore SCOPE SAVE
  configuration list|inspect KEY
  module list
  package list
  shutdown

  --connect HOST:PORT[/ROUTE]   Administration endpoint. Route defaults to /admin.
  --principal ID                Administrator identity.
  --credential-file PATH        Token file. Must not be world-accessible.
  --ca-file PATH                CA certificate used to verify the server.
  --json                        Write the result as JSON.
  --confirm                     Confirm a disruptive command. Required when not interactive.
  --connect-timeout MS          Connection timeout in milliseconds.
  --request-timeout MS          Request timeout in milliseconds.
  --ui                          Open the Sulfur UI.
  --help                        Show this help, or help for the command that follows.

With no command, bluelava-admin reads commands from the terminal until EOF.
Secrets are read from the credential file or a prompt, never from the command line.
Exit codes: 0 success or accepted, 1 failure, 2 usage, 3 connection, 4 denied, 5 confirmation.`;

bool parseAdminArguments(const(string)[] arguments, out AdminInvocation invocation, out string error)
{
    string[] positionals;
    for (size_t index = 0; index < arguments.length; ++index)
    {
        string argument = arguments[index];
        if (argument == "--")
        {
            positionals ~= arguments[index + 1 .. $];
            break;
        }
        if (argument.length < 2 || argument[0] != '-' || argument == "-")
        {
            positionals ~= argument;
            continue;
        }
        string name = argument;
        string value;
        bool takesValue = name != "--json" && name != "--confirm" && name != "--ui" && name != "--help";
        if (takesValue)
        {
            auto equals = argument.indexOf('=');
            if (equals > 0)
            {
                name = argument[0 .. equals];
                value = argument[equals + 1 .. $];
            }
            else if (index + 1 >= arguments.length)
            {
                error = "Option '" ~ name ~ "' needs a value.";
                return false;
            }
            else
            {
                ++index;
                value = arguments[index];
            }
        }
        try
        {
            switch (name)
            {
            case "--connect":
                if (!parseConnect(value, invocation, error))
                {
                    return false;
                }
                break;
            case "--principal":
                invocation.principal = value;
                break;
            case "--credential-file":
                invocation.credentialFile = value;
                break;
            case "--ca-file":
                invocation.caFile = value;
                break;
            case "--json":
                invocation.json = true;
                break;
            case "--confirm":
                invocation.confirm = true;
                break;
            case "--ui":
                invocation.ui = true;
                break;
            case "--help":
                invocation.showHelp = true;
                break;
            case "--connect-timeout":
                invocation.connectTimeoutMs = value.to!uint;
                break;
            case "--request-timeout":
                invocation.requestTimeoutMs = value.to!uint;
                break;
            default:
                error = "Unknown option '" ~ name ~ "'.";
                return false;
            }
        }
        catch (ConvException)
        {
            error = "Option '" ~ name ~ "' has an invalid value '" ~ value ~ "'.";
            return false;
        }
    }
    if (invocation.showHelp && positionals.length == 0)
    {
        return true;
    }
    if (positionals.length == 0)
    {
        invocation.interactive = !invocation.ui;
        return true;
    }
    if (positionals[0] == "help")
    {
        invocation.showHelp = true;
        invocation.helpTopic = positionals.length > 1 ? positionals[1] : null;
        return true;
    }
    invocation.command = positionals[0];
    string[] rest = positionals[1 .. $];
    if (!splitCommand(invocation.command, rest, invocation, error))
    {
        return false;
    }
    return true;
}

bool adminCommandOperation(const AdminInvocation invocation, out string operation, out PropertyValue parameters,
    out string error)
{
    parameters = propMap(null);
    PropertyMapEntry[] entries;
    void add(string key, PropertyValue value)
    {
        entries ~= PropertyMapEntry(key, value);
    }
    switch (invocation.command)
    {
    case "status":
        operation = "status";
        break;
    case "participant":
        operation = "participant." ~ invocation.action;
        if (invocation.action != "list")
        {
            try
            {
                add("id", propUint(invocation.arguments[0].to!ulong));
            }
            catch (ConvException)
            {
                error = "Participant ID must be a number.";
                return false;
            }
        }
        if (invocation.action == "disconnect" && invocation.arguments.length > 1)
        {
            add("reason", propString(invocation.arguments[1]));
        }
        break;
    case "admission":
        operation = "admission." ~ invocation.action;
        break;
    case "domain":
        operation = invocation.action == "time-scale" ? "domain.timeScale" : "domain." ~ invocation.action;
        if (invocation.action != "list")
        {
            add("id", propString(invocation.arguments[0]));
        }
        if (invocation.action == "time-scale")
        {
            add("value", propFloat(invocation.arguments[1].to!double));
        }
        break;
    case "session":
        operation = invocation.action == "new" ? "session.new" : "session." ~ invocation.action;
        break;
    case "save":
        operation = "save." ~ invocation.action;
        if (invocation.action == "list" && invocation.arguments.length == 1)
        {
            add("scope", propString(invocation.arguments[0]));
        }
        if (invocation.action == "inspect" || invocation.action == "create" || invocation.action == "restore")
        {
            add("scope", propString(invocation.arguments[0]));
            add("save", propString(invocation.arguments[1]));
        }
        break;
    case "configuration":
        operation = "configuration." ~ invocation.action;
        if (invocation.action == "inspect")
        {
            add("key", propString(invocation.arguments[0]));
        }
        break;
    case "module":
        operation = "module.list";
        break;
    case "package":
        operation = "package.list";
        break;
    case "shutdown":
        operation = "shutdown";
        break;
    default:
        error = "Unknown command '" ~ invocation.command ~ "'.";
        return false;
    }
    if (invocation.confirm)
    {
        add("confirm", propBool(true));
    }
    parameters = propMap(entries);
    if (!invocation.confirm && !invocation.interactive && adminOperationRequiresConfirmation(operation))
    {
        error = "Command '" ~ operation ~ "' needs --confirm.";
        return false;
    }
    return true;
}

bool readCredentialFile(string path, out immutable(ubyte)[] secret, out string error)
{
    if (!isFile(path))
    {
        error = "Credential file does not exist.";
        return false;
    }
    uint attributes = getAttributes(path);
    if ((attributes & 63) != 0)
    {
        error = "Credential file must not be readable by group or other.";
        return false;
    }
    string text = cast(string) read(path);
    text = text.strip();
    if (text.length == 0)
    {
        error = "Credential file is empty.";
        return false;
    }
    secret = cast(immutable(ubyte)[]) text.idup;
    return true;
}

void writeAdminHelp(string topic)
{
    if (topic.length == 0)
    {
        writeln(adminUsage);
        return;
    }
    writeln(adminUsage);
    writeln();
    writeln("Help for '", topic, "' is included in the command list above.");
}

private bool splitCommand(string command, string[] rest, ref AdminInvocation invocation, out string error)
{
    switch (command)
    {
    case "status":
    case "shutdown":
        if (rest.length != 0)
        {
            error = "Command '" ~ command ~ "' does not take arguments.";
            return false;
        }
        return true;
    case "module":
    case "package":
        if (rest.length != 1 || rest[0] != "list")
        {
            error = "Usage: " ~ command ~ " list";
            return false;
        }
        invocation.action = "list";
        return true;
    case "participant":
        return takeAction(command, ["list", "inspect", "disconnect"], [0, 1, 1], rest, invocation, error);
    case "admission":
        return takeAction(command, ["status", "open", "close"], [0, 0, 0], rest, invocation, error);
    case "domain":
        return takeAction(command, ["list", "inspect", "start", "pause", "resume", "stop", "time-scale"],
            [0, 1, 1, 1, 1, 1, 2], rest, invocation, error);
    case "session":
        return takeAction(command, ["status", "new", "pause", "resume", "end", "continue"],
            [0, 0, 0, 0, 0, 0], rest, invocation, error);
    case "save":
        if (rest.length == 0)
        {
            error = "Usage: save list|inspect|create|restore";
            return false;
        }
        invocation.action = rest[0];
        invocation.arguments = rest[1 .. $];
        if (invocation.action == "list" && invocation.arguments.length > 1)
        {
            error = "Usage: save list [SCOPE]";
            return false;
        }
        if ((invocation.action == "inspect" || invocation.action == "create" ||
                invocation.action == "restore") && invocation.arguments.length != 2)
        {
            error = "Usage: save " ~ invocation.action ~ " SCOPE SAVE";
            return false;
        }
        if (invocation.action != "list" && invocation.action != "inspect" &&
            invocation.action != "create" && invocation.action != "restore")
        {
            error = "Unknown save command '" ~ invocation.action ~ "'.";
            return false;
        }
        return true;
    case "configuration":
        return takeAction(command, ["list", "inspect"], [0, 1], rest, invocation, error);
    default:
        error = "Unknown command '" ~ command ~ "'.";
        return false;
    }
}

private bool takeAction(string command, const(string)[] actions, const(size_t)[] counts, string[] rest,
    ref AdminInvocation invocation, out string error)
{
    if (rest.length == 0)
    {
        error = "Usage: " ~ command ~ " " ~ actions[0];
        return false;
    }
    invocation.action = rest[0];
    invocation.arguments = rest[1 .. $];
    foreach (index, action; actions)
    {
        if (action == invocation.action)
        {
            size_t expected = counts[index];
            bool extraReason = command == "participant" && action == "disconnect" &&
                invocation.arguments.length == expected + 1;
            if (invocation.arguments.length != expected && !extraReason)
            {
                error = "Usage: " ~ command ~ " " ~ action ~ (expected == 0 ? "" :
                    expected == 1 ? " ID" : " ID VALUE");
                return false;
            }
            return true;
        }
    }
    error = "Unknown " ~ command ~ " command '" ~ invocation.action ~ "'.";
    return false;
}

private bool parseConnect(string value, ref AdminInvocation invocation, out string error)
{
    import std.string : lastIndexOf;
    auto slash = value.indexOf('/');
    string endpoint = slash > 0 ? value[0 .. slash] : value;
    if (slash > 0)
    {
        invocation.route = value[slash .. $];
    }
    auto colon = endpoint.lastIndexOf(':');
    if (colon <= 0 || colon >= endpoint.length - 1)
    {
        error = "--connect must look like HOST:PORT or HOST:PORT/route.";
        return false;
    }
    invocation.host = endpoint[0 .. colon];
    try
    {
        invocation.port = endpoint[colon + 1 .. $].to!ushort;
    }
    catch (ConvException)
    {
        error = "--connect must look like HOST:PORT or HOST:PORT/route.";
        return false;
    }
    if (invocation.port == 0 || invocation.route.length < 2 || invocation.route[0] != '/')
    {
        error = "--connect must look like HOST:PORT or HOST:PORT/route.";
        return false;
    }
    return true;
}

void promptLine(string label, out string line)
{
    import std.stdio : readln;
    write(label);
    line = readln();
    if (line !is null)
    {
        line = line.strip();
    }
}
