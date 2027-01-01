// SPDX-License-Identifier: GPL-3.0-or-later
module bluelava.cli.multiplayer;

import bluelava.cli.options : CliOptions;
import core.atomic : atomicLoad, atomicStore;
import core.thread : Thread;
import core.time : msecs;
import std.algorithm.searching : canFind;
import std.conv : to;
import std.exception : enforce;
import std.file : mkdirRecurse, readText, tempDir, rmdirRecurse;
import std.json : JSONValue, parseJSON;
import std.path : buildPath;
import std.process : Config, environment, kill, Pid, spawnProcess, tryWait, wait;
import std.stdio : File, stderr;
import std.uuid : randomUUID;

private struct Instance
{
    string name;
    string[] command;
    Pid pid;
}

private string[] extraArguments(JSONValue entry)
{
    string[] result;
    if (auto args = "args" in entry)
        foreach (arg; args.array)
            result ~= arg.str;
    if (auto overrides = "overrides" in entry)
        foreach (key, value; overrides.object)
        {
            enforce(["--size", "--frames", "--principal", "--display-name",
                "--connect", "--network-ca", "--manifest"].canFind(key));
            result ~= [key, value.str];
        }
    return result;
}

private Instance[] plan(JSONValue profile, string[] base, string cooked, string root)
{
    enforce(!base.canFind("--precooked-root"));
    auto count = profile["players"].integer;
    enforce(count >= 1 && count <= 16);
    JSONValue[] entries;
    if (auto list = "instances" in profile)
        entries = list.array;
    enforce(entries.length <= count);
    Instance[] group;
    if (auto host = "authority" in profile)
        group ~= Instance("authority", [(*host)["binary"].str, "--content-root",
            buildPath(cooked, "content")] ~ extraArguments(*host));

    foreach (i; 0 .. count)
    {
        string name = "client-" ~ (i + 1).to!string;
        auto command = base ~ ["--precooked-root", cooked];
        if (i < entries.length)
        {
            auto entry = entries[cast(size_t) i];
            if (auto label = "name" in entry)
                name = label.str;
            auto extra = extraArguments(entry);
            enforce(!extra.canFind("--precooked-root") && !extra.canFind("--project"));
            command ~= extra;
        }
        enforce(name.length && name.length <= 64 && !name.canFind!(c => c < 32 || c == 127));
        enforce(!group.canFind!(p => p.name == name));
        group ~= Instance(name, command);
    }

    foreach (i, ref member; group)
    {
        foreach (arg; member.command)
            enforce(!arg.canFind('\0') && arg != "--save-store" && arg != "--user-config");
        auto dir = buildPath(root, i.to!string);
        auto saves = buildPath(dir, "saves");
        mkdirRecurse(saves);
        member.command ~= ["--save-store", "saves=" ~ saves];
        if (i != 0 || !("authority" in profile))
        {
            auto prefs = buildPath(dir, "preferences");
            mkdirRecurse(prefs);
            member.command ~= ["--user-config", prefs];
        }
    }
    return group;
}

private shared bool interrupted;
version (Windows)
{
    import core.sys.windows.windows;
    private extern (Windows) BOOL interrupt(DWORD event) nothrow @nogc
    {
        atomicStore(interrupted, true);
        return TRUE;
    }

    private bool stopRequested()
    {
        DWORD bytes;
        return !PeekNamedPipe(GetStdHandle(STD_INPUT_HANDLE), null, 0, null, &bytes, null) || bytes != 0;
    }
    private enum sink = "NUL";
}
else
{
    import core.sys.posix.signal : signal, SIGINT, SIGTERM, SIGKILL;
    import core.sys.posix.poll : poll, pollfd, POLLIN;
    private extern (C) void interrupt(int) nothrow @nogc
    {
        atomicStore(interrupted, true);
    }

    private bool stopRequested()
    {
        pollfd input = pollfd(0, POLLIN);
        return poll(&input, 1, 0) > 0;
    }
    private enum sink = "/dev/null";
}

private int supervise(Instance[] group, string[string] env, bool delegate() stopping)
{
    atomicStore(interrupted, false);
    version (Windows)
    {
        SetConsoleCtrlHandler(&interrupt, TRUE);
        scope (exit) SetConsoleCtrlHandler(&interrupt, FALSE);
    }
    else
    {
        auto previous = signal(SIGINT, &interrupt);
        auto terminate = signal(SIGTERM, &interrupt);
        scope (exit)
        {
            signal(SIGINT, previous);
            signal(SIGTERM, terminate);
        }
    }

    void stopAll()
    {
        foreach (ref member; group)
        {
            if (member.pid is null) continue;
            try
            {
                version (Windows) kill(member.pid, 1);
                else kill(member.pid, SIGKILL);
            }
            catch (Exception) {}
            try { wait(member.pid); }
            catch (Exception) {}
        }
    }

    scope (exit) stopAll();
    foreach (ref member; group)
    {
        if (atomicLoad(interrupted) || (stopping !is null && stopping())) return 0;
        // Raw runtime diagnostics can contain authentication data.
        auto output = File(sink, "w");
        stderr.writeln("[", member.name, "] starting");
        member.pid = spawnProcess(member.command, File(sink), output, output, env, Config.suppressConsole);
        stderr.writeln("[", member.name, "] pid ", member.pid.processID);
    }
    while (!atomicLoad(interrupted) && !(stopping !is null && stopping()))
    {
        foreach (ref member; group)
        {
            auto status = tryWait(member.pid);
            if (!status.terminated) continue;
            member.pid = null;
            stderr.writeln("[", member.name, "] exited ", status.status, ". Stopping group.");
            return status.status;
        }
        Thread.sleep(30.msecs);
    }
    stderr.writeln("Stopping multiplayer group.");
    return 0;
}

int runGroup(const CliOptions options, string[] base, string cooked, string[string] env)
{
    try
    {
        auto file = options.launchConfig.length ? options.launchConfig : environment.get("BLUELAVA_LAUNCH_CONFIG");
        auto profile = parseJSON(file.length ? readText(file) : "{\"players\":2}");
        auto root = buildPath(tempDir(), "bluelava-" ~ randomUUID().to!string);
        mkdirRecurse(root);
        scope (exit) rmdirRecurse(root);
        return supervise(plan(profile, base, cooked, root), env,
            () => options.designerGroup && stopRequested());
    }
    catch (Exception)
    {
        stderr.writeln("Multiplayer launch failed. Check profile, executable paths and writable storage.");
        return 1;
    }
}

unittest
{
    import bluelava.cli.options : parseCliOptions;
    import std.exception : assertThrown;
    CliOptions options;
    string error;
    assert(parseCliOptions(["run", "--launch-config", "local.json", "--", "--frames", "7"],
        options, error), error);
    assert(options.multiplayer && options.launchConfig == "local.json");
    assert(options.playerArgs == ["--frames", "7"]);
    auto root = buildPath(tempDir(), "bluelava-test-" ~ randomUUID().to!string);
    mkdirRecurse(root);
    scope (exit) rmdirRecurse(root);
    auto profile = parseJSON(`{"players":2,"instances":[{"name":"Alice","args":["--new-game"]},
        {"name":"Bob","overrides":{"--size":"640x480"}}]}`);
    auto clients = plan(profile, ["player"], "build", root);
    assert(clients.length == 2 && clients[0].name == "Alice" && clients[1].name == "Bob");
    assert(clients[0].command.canFind("--new-game") && clients[1].command.canFind("640x480"));
    assert(clients[0].command[$-1] != clients[1].command[$-1]);
    assert(clients[0].command[$-3] != clients[1].command[$-3]);
    assertThrown(plan(profile, ["player", "--save-store", "saves=shared"], "build", root));
    assertThrown(plan(parseJSON(`{"players":0}`), ["player"], "build", root));

    version (Windows)
    {
        clients[0].command = ["ping.exe", "-n", "30", "127.0.0.1"];
        clients[1].command = ["ping.exe", "-invalid-option"];
    }
    else
    {
        clients[0].command = ["/bin/sleep", "30"];
        clients[1].command = ["/bin/sh", "-c", "exit 1"];
    }
    assert(supervise(clients, null, null) == 1);
    assert(clients[0].pid !is null && clients[1].pid is null);
    // wait caches the termination status once the supervisor reaps the sibling.
    assert(wait(clients[0].pid) != 0);

    clients[1].command = clients[0].command;
    foreach (ref client; clients) client.pid = null;
    assert(supervise(clients, null, () => clients[1].pid !is null) == 0);
    foreach (client; clients) assert(wait(client.pid) != 0);

    clients[1].command = [buildPath(root, "missing-binary")];
    foreach (ref client; clients) client.pid = null;
    assertThrown(supervise(clients, null, null));
    assert(wait(clients[0].pid) != 0);
}
