// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.admin.main;

import bluelava.admin.client : AdminClient, AdminClientState;
import bluelava.admin.commands : AdminInvocation, adminCommandOperation, adminUsage, parseAdminArguments,
    promptLine, readCredentialFile, writeAdminHelp;
import bluelava.admin.console : runAdminConsole;
import bluelava.admin.link : WebTransportAdminLink;
import bluelava.admin.output : adminExitCode, formatAdminReply;
import bluelava.admin.protocol : AdminReply, adminOperationRequiresConfirmation;
import bluelava.core.authentication : ParticipantCredential;
import bluelava.core.protocol : ProtocolStatus;
import bluelava.core.persistence_model : propBool, propMap;
import bluelava.core.types : PropertyMapEntry, PropertyValue;
version (Windows)
{
    import core.sys.windows.windows : GetConsoleMode, SetConsoleMode, GetStdHandle,
        STD_INPUT_HANDLE, ENABLE_ECHO_INPUT, DWORD;

    private bool interactiveConsole()
    {
        DWORD mode;
        return GetConsoleMode(GetStdHandle(STD_INPUT_HANDLE), &mode) != 0;
    }
}
else
{
    import core.sys.posix.termios : ECHO, TCSANOW, tcgetattr, tcsetattr, termios;
    import core.sys.posix.unistd : isatty;

    private bool interactiveConsole()
    {
        return isatty(0) != 0;
    }
}
import std.algorithm.searching : canFind;
import std.datetime.systime : Clock;
import std.stdio : readln, stderr, stdin, write, writeln;
import std.string : split, strip;

int main(string[] arguments)
{
    AdminInvocation invocation;
    string error;
    if (!parseAdminArguments(arguments[1 .. $], invocation, error))
    {
        stderr.writeln("bluelava-admin: ", error);
        return 2;
    }
    if (invocation.showHelp)
    {
        writeAdminHelp(invocation.helpTopic);
        return 0;
    }
    if (invocation.host.length == 0 || invocation.principal.length == 0 || invocation.caFile.length == 0)
    {
        stderr.writeln("bluelava-admin: --connect, --principal, and --ca-file are required.");
        stderr.writeln(adminUsage);
        return 2;
    }
    immutable(ubyte)[] secret;
    bool interactive = invocation.interactive || invocation.ui;
    if (invocation.credentialFile.length != 0)
    {
        if (!readCredentialFile(invocation.credentialFile, secret, error))
        {
            stderr.writeln("bluelava-admin: ", error);
            return 2;
        }
    }
    else if (!interactive || !interactiveConsole() || !promptSecret(secret, error))
    {
        stderr.writeln("bluelava-admin: ",
            error.length != 0 ? error : "a credential file is required.");
        return 2;
    }

    auto link = new WebTransportAdminLink();
    auto client = new AdminClient();
    link.bind(client);
    if (!link.open(invocation.host, invocation.port, invocation.route, invocation.caFile,
        invocation.connectTimeoutMs))
    {
        stderr.writeln("bluelava-admin: ", link.diagnostic());
        return 3;
    }
    scope (exit) link.close();
    ParticipantCredential credential;
    credential.scheme = "token";
    credential.principal = invocation.principal;
    credential.secret = secret;
    secret = null;
    if (client.connect(link, credential, invocation.principal) != ProtocolStatus.success)
    {
        stderr.writeln("bluelava-admin: could not send hello.");
        return 3;
    }
    credential.secret = null;
    long started = Clock.currStdTime();
    while (client.state() == AdminClientState.connecting)
    {
        if (!link.pump())
        {
            break;
        }
        if ((Clock.currStdTime() - started) / 10_000 >= invocation.connectTimeoutMs)
        {
            break;
        }
    }
    if (client.state() != AdminClientState.ready)
    {
        stderr.writeln("bluelava-admin: ",
            client.closeDiagnostic().length != 0 ? client.closeDiagnostic() : "connection failed.");
        return 3;
    }
    if (invocation.ui)
    {
        return runAdminConsole(client, { return link.pump(); }, invocation.requestTimeoutMs);
    }
    if (!invocation.interactive)
    {
        return runOne(client, link, invocation);
    }
    writeln("Connected as ", client.principal(), ". Enter a command, or help. EOF exits.");
    int code = 0;
    foreach (line; stdin.byLine())
    {
        string text = line.strip().idup;
        if (text.length == 0)
        {
            continue;
        }
        if (text == "help")
        {
            writeAdminHelp(null);
            continue;
        }
        AdminInvocation command = invocation;
        command.interactive = true;
        command.command = null;
        command.action = null;
        command.arguments = null;
        if (!parseAdminArguments(text.split(), command, error))
        {
            stderr.writeln("bluelava-admin: ", error);
            code = 2;
            continue;
        }
        command.host = invocation.host;
        command.interactive = true;
        int next = runOne(client, link, command);
        code = next;
        if (client.state() != AdminClientState.ready)
        {
            break;
        }
    }
    return code;
}

private int runOne(AdminClient client, WebTransportAdminLink link, AdminInvocation invocation)
{
    string operation;
    PropertyValue parameters;
    string error;
    if (!adminCommandOperation(invocation, operation, parameters, error))
    {
        stderr.writeln("bluelava-admin: ", error);
        return error.canFind("needs --confirm") ? 5 : 2;
    }
    if (invocation.interactive && adminOperationRequiresConfirmation(operation) && !invocation.confirm)
    {
        string answer;
        promptLine("Type 'yes' to " ~ operation ~ ": ", answer);
        if (answer != "yes")
        {
            stderr.writeln("bluelava-admin: not confirmed.");
            return 5;
        }
        PropertyMapEntry[] entries;
        foreach (entry; parameters.mapValue)
        {
            entries ~= PropertyMapEntry(entry.key, entry.value);
        }
        entries ~= PropertyMapEntry("confirm", propBool(true));
        parameters = propMap(entries);
    }
    long started = Clock.currStdTime();
    AdminReply reply = client.request(operation, parameters, {
        bool open = link.pump();
        bool pending = (Clock.currStdTime() - started) / 10_000 < invocation.requestTimeoutMs;
        return open && pending;
    });
    writeln(formatAdminReply(reply, invocation.json));
    return adminExitCode(reply);
}

private bool promptSecret(out immutable(ubyte)[] secret, out string error)
{
    version (Windows)
    {
        auto input = GetStdHandle(STD_INPUT_HANDLE);
        DWORD original;
        if (!GetConsoleMode(input, &original) ||
            !SetConsoleMode(input, original & ~cast(DWORD) ENABLE_ECHO_INPUT))
        {
            error = "unable to hide credential input.";
            return false;
        }
    }
    else
    {
        termios original;
        if (tcgetattr(0, &original) != 0)
        {
            error = "unable to read the terminal settings.";
            return false;
        }
        termios hidden = original;
        hidden.c_lflag &= ~ECHO;
        if (tcsetattr(0, TCSANOW, &hidden) != 0)
        {
            error = "unable to hide credential input.";
            return false;
        }
    }
    scope (exit)
    {
        version (Windows)
        {
            SetConsoleMode(input, original);
        }
        else
        {
            tcsetattr(0, TCSANOW, &original);
        }
    }
    write("Credential: ");
    string line = readln();
    writeln();
    if (line is null)
    {
        error = "no credential was entered.";
        return false;
    }
    line = line.strip();
    if (line.length == 0)
    {
        error = "no credential was entered.";
        return false;
    }
    secret = cast(immutable(ubyte)[]) line.idup;
    return true;
}
