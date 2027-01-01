// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.build_process;

import bluelava.designer.designer : BuildRunner;
import bluelava.designer.player_link : RunInput;
import bluelava.sulfur.native;
import core.stdc.errno : EAGAIN, EINTR, errno;
version (Windows)
{
    import core.sys.windows.windows : PeekNamedPipe, ReadFile, DWORD;
}
else
{
    import core.sys.posix.fcntl : F_GETFL, F_SETFL, O_NONBLOCK, fcntl;
    import core.sys.posix.signal : pthread_sigmask, SIG_BLOCK, SIG_SETMASK, sigaddset, sigemptyset, SIGKILL, SIGPIPE,
        sigset_t, sigtimedwait, timespec;
    import core.sys.posix.unistd : close, read;
}
import std.algorithm.searching : canFind;
import std.conv : to;
import std.process : Config, Pid, kill, pipe, Pipe, spawnProcess, tryWait, wait;
import std.stdio : File, stderr;

version (Windows)
{
    private enum nullDevice = "NUL";
}
else
{
    private enum nullDevice = "/dev/null";
}

private enum systemCallPidfdOpen = 434;

private extern (C) long syscall(long number, ...) nothrow @nogc;

/// Shows a folder in the desktop's file manager without waiting for it.
bool openFolder(string path, out string error)
{
    version (Windows)
    {
        enum opener = "explorer.exe";
    }
    else
    {
        enum opener = "xdg-open";
    }
    try
    {
        cast(void) spawnProcess([opener, path], null, Config.detached);
        return true;
    }
    catch (Exception ex)
    {
        error = "unable to open '" ~ path ~ "': " ~ ex.msg;
        return false;
    }
}

/// Runs one child process on the owner thread's Sulfur event loop: its combined standard output
/// and error arrive through `onOutput` as they are written, and `onFinished` receives its exit
/// status once it has exited and closed its output. Nothing blocks the loop while it runs.
final class BuildProcess : BuildRunner, RunInput
{
    private sulfur_event_loop* loop;
    private void delegate(const(char)[] text) onOutput;
    private void delegate(int status) onFinished;
    private Pid process;
    private File outputReader;
    /// Open while a run that the Designer connects to waits for commands.
    private File inputWriter;
    private bool multiplayer;
    private int exitDescriptor = -1;
    private sulfur_event_source outputSource;
    private sulfur_event_source exitSource;
    private bool outputWatched;
    private bool exitWatched;
    private bool outputClosed;
    private bool exited;
    private int exitStatus;

    this(sulfur_event_loop* loop, void delegate(const(char)[] text) onOutput,
        void delegate(int status) onFinished)
    {
        this.loop = loop;
        this.onOutput = onOutput;
        this.onFinished = onFinished;
    }

    bool isRunning() const
    {
        return process !is null;
    }

    bool start(const string[] arguments, out string error)
    {
        if (process !is null)
        {
            error = "a build is already running.";
            return false;
        }
        if (loop is null || arguments.length == 0)
        {
            error = "the build process has no event loop or command.";
            return false;
        }
        Pipe output;
        try
        {
            File input = File(nullDevice);
            multiplayer = arguments.canFind("--designer-multiplayer");
            if (multiplayer || arguments.canFind("--designer-link"))
            {
                Pipe commands = pipe();
                input = commands.readEnd;
                inputWriter = commands.writeEnd;
            }
            output = pipe();
            process = spawnProcess(arguments, input, output.writeEnd, output.writeEnd, null,
                Config.suppressConsole);
        }
        catch (Exception ex)
        {
            error = "unable to start '" ~ arguments[0] ~ "': " ~ ex.msg;
            process = null;
            releaseInput();
            return false;
        }
        output.writeEnd.close();
        outputReader = output.readEnd;
        outputClosed = false;
        exited = false;
        exitStatus = 0;

        version (Windows)
        {
            if (sulfur_event_loop_every(loop, 16_000_000, &pollBuild, cast(void*) this,
                &outputSource) != SULFUR_STATUS_SUCCESS)
            {
                error = "unable to monitor the build process.";
                abandon();
                return false;
            }
            outputWatched = true;
        }
        else
        {
            int descriptor = outputReader.fileno;
            int flags = fcntl(descriptor, F_GETFL);
            if (flags < 0 || fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) < 0)
            {
                error = "unable to read the build output without blocking.";
                abandon();
                return false;
            }
            sulfur_status status = sulfur_event_loop_add_source(loop, descriptor, SULFUR_EVENT_READABLE,
                null, &outputReady, null, cast(void*) this, &outputSource);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                error = "unable to watch the build output: " ~ sulfur_status_string(status).to!string ~ ".";
                abandon();
                return false;
            }
            outputWatched = true;

            exitDescriptor = cast(int) syscall(systemCallPidfdOpen, process.processID, 0);
            if (exitDescriptor < 0)
            {
                error = "unable to watch the build process for its exit.";
                abandon();
                return false;
            }
            status = sulfur_event_loop_add_source(loop, exitDescriptor, SULFUR_EVENT_READABLE,
                null, &exitReady, null, cast(void*) this, &exitSource);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                error = "unable to watch the build process: " ~ sulfur_status_string(status).to!string ~ ".";
                abandon();
                return false;
            }
            exitWatched = true;
        }
        return true;
    }

    /// Passes a line to the standard input of a run that the Designer connects to.
    bool sendLine(string line)
    {
        if (process is null || !inputWriter.isOpen)
        {
            return false;
        }
        version (Posix)
        {
            // The game can end at any time, and writing to it must not end the Designer.
            sigset_t pipeSignal, previous;
            sigemptyset(&pipeSignal);
            sigaddset(&pipeSignal, SIGPIPE);
            pthread_sigmask(SIG_BLOCK, &pipeSignal, &previous);
            scope (exit)
            {
                timespec none;
                cast(void) sigtimedwait(&pipeSignal, null, &none);
                pthread_sigmask(SIG_SETMASK, &previous, null);
            }
        }
        try
        {
            inputWriter.rawWrite(line ~ "\n");
            inputWriter.flush();
            return true;
        }
        catch (Exception)
        {
            releaseInput();
            return false;
        }
    }

    private void releaseInput()
    {
        try
        {
            inputWriter.close();
        }
        catch (Exception)
        {
        }
    }

    /// Stops a running build and releases its descriptors without reporting completion.
    void cancel()
    {
        if (process !is null)
        {
            abandon();
        }
    }

    private void abandon()
    {
        try
        {
            if (multiplayer)
            {
                // EOF asks the supervisor to stop and reap every child before exiting.
                releaseInput();
            }
            else version (Windows)
            {
                kill(process, 1);
            }
            else
            {
                kill(process, SIGKILL);
            }
        }
        catch (Exception)
        {
        }
        releaseInput();
        releaseOutput();
        releaseExitWatch();
        try
        {
            cast(void) wait(process);
        }
        catch (Exception)
        {
        }
        process = null;
    }

    private void releaseOutput()
    {
        version (Posix)
        {
            if (outputWatched)
        {
            cast(void) sulfur_event_loop_remove_source(loop, outputSource);
            outputWatched = false;
        }
        }
        if (outputReader.isOpen)
        {
            outputReader.close();
        }
        outputClosed = true;
    }

    private void releaseExitWatch()
    {
        version (Windows)
        {
            if (outputWatched && (outputClosed || !exited))
            {
                cast(void) sulfur_event_loop_cancel_timer(loop, outputSource);
                outputWatched = false;
            }
        }
        if (exitWatched)
        {
            cast(void) sulfur_event_loop_remove_source(loop, exitSource);
            exitWatched = false;
        }
        version (Posix)
        {
            if (exitDescriptor >= 0)
        {
            cast(void) close(exitDescriptor);
            exitDescriptor = -1;
        }
        }
    }

    private void drainOutput()
    {
        char[4096] buffer;
        while (!outputClosed)
        {
            version (Windows)
            {
                DWORD available, received;
                if (!PeekNamedPipe(outputReader.windowsHandle, null, 0, null, &available, null))
                {
                    releaseOutput();
                    return;
                }
                if (!available)
                {
                    return;
                }
                if (!ReadFile(outputReader.windowsHandle, buffer.ptr,
                    available < buffer.length ? available : cast(DWORD) buffer.length, &received, null))
                {
                    releaseOutput();
                    return;
                }
                auto count = cast(int) received;
            }
            else
            {
                auto count = read(outputReader.fileno, buffer.ptr, buffer.length);
            }
            if (count > 0)
            {
                onOutput(buffer[0 .. count]);
            }
            else if (count == 0)
            {
                releaseOutput();
            }
            else if (errno == EINTR)
            {
                continue;
            }
            else if (errno == EAGAIN)
            {
                return;
            }
            else
            {
                onOutput("bluelava-designer: reading the build output failed.\n");
                releaseOutput();
            }
        }
    }

    private void collectExit()
    {
        auto result = tryWait(process);
        if (!result.terminated)
        {
            return;
        }
        exitStatus = result.status;
        exited = true;
        releaseExitWatch();
    }

    private void finishWhenDone()
    {
        if (process is null || !outputClosed || !exited)
        {
            return;
        }
        process = null;
        releaseInput();
        onFinished(exitStatus);
    }

    version (Windows)
    {
        private static extern (C) void pollBuild(void* user)
        {
            auto self = cast(BuildProcess) user;
            try
            {
                self.drainOutput();
                if (!self.exited)
                {
                    self.collectExit();
                }
                if (self.exited && self.outputClosed)
                {
                    self.releaseExitWatch();
                    self.finishWhenDone();
                }
            }
            catch (Exception ex)
            {
                reportCallbackFailure(ex);
            }
        }
    }

    private static extern (C) sulfur_status outputReady(void* user, uint readiness)
    {
        try
        {
            auto self = cast(BuildProcess) user;
            self.drainOutput();
            self.finishWhenDone();
        }
        catch (Exception ex)
        {
            reportCallbackFailure(ex);
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private static extern (C) sulfur_status exitReady(void* user, uint readiness)
    {
        try
        {
            auto self = cast(BuildProcess) user;
            self.collectExit();
            self.finishWhenDone();
        }
        catch (Exception ex)
        {
            reportCallbackFailure(ex);
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private static void reportCallbackFailure(Exception ex) nothrow
    {
        try
        {
            stderr.writeln("bluelava-designer: build process: ", ex.msg);
        }
        catch (Exception)
        {
        }
    }
}
