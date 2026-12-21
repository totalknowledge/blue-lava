// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.standard_streams;

/// Gives a windowed executable usable standard output and error streams. Windows starts a
/// GUI-subsystem process without a console, and writing to a stream its parent did not redirect
/// fails. Each such stream goes to the console of the process that started it when there is one,
/// and to the null device otherwise. Streams the parent redirected are kept. Elsewhere this does
/// nothing.
void connectStandardStreams() @trusted nothrow @nogc
{
    version (Windows)
    {
        import core.stdc.stdio : freopen, stderr, stdout;
        import core.sys.windows.windows : ATTACH_PARENT_PROCESS, AttachConsole, DWORD, GetStdHandle, HANDLE,
            INVALID_HANDLE_VALUE, STD_ERROR_HANDLE, STD_OUTPUT_HANDLE;

        static bool connected(DWORD standardHandle) nothrow @nogc
        {
            HANDLE handle = GetStdHandle(standardHandle);
            return handle !is null && handle != INVALID_HANDLE_VALUE;
        }

        immutable bool outputConnected = connected(STD_OUTPUT_HANDLE);
        immutable bool errorConnected = connected(STD_ERROR_HANDLE);
        if (outputConnected && errorConnected)
        {
            return;
        }
        const(char)* destination = AttachConsole(ATTACH_PARENT_PROCESS) ? "CONOUT$".ptr : "NUL".ptr;
        if (!outputConnected)
        {
            cast(void) freopen(destination, "w", stdout);
        }
        if (!errorConnected)
        {
            cast(void) freopen(destination, "w", stderr);
        }
    }
}
