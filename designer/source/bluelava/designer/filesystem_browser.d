// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.filesystem_browser;

import bluelava.sulfur.native;
import core.stdc.errno : EAGAIN, EINTR, errno;
import core.sync.mutex : Mutex;
version (Posix) import core.sys.posix.fcntl : F_GETFL, F_SETFL, O_NONBLOCK, fcntl;
version (Posix) import core.sys.posix.unistd : read, write;
import core.thread : Thread;
import std.algorithm.sorting : sort;
import std.array : appender;
import std.conv : to;
import std.datetime.systime : SysTime;
import std.file : DirEntry, SpanMode, dirEntries, exists, getSize, isDir, isFile, isSymlink, mkdir,
    readText;
import std.format : format;
import std.path : absolutePath, baseName, buildNormalizedPath, buildPath, dirName, extension, isAbsolute;
import std.process : environment, pipe, Pipe;
import std.stdio : File, stderr;
import std.string : icmp, split, splitLines, strip, toLower;

enum browseFolderIcon = "builtin://branding/designer/folder.svg";
enum browseFileIcon = "builtin://branding/designer/file.svg";

enum BrowseMode
{
    selectDirectory,
    selectFile,
    saveFile,
}

enum BrowseSortColumn
{
    name,
    type,
    size,
    modified,
}

struct BrowseEntry
{
    string name;
    string path;
    bool directory;
    string typeLabel;
    ulong size;
    bool hasSize;
    SysTime modified;
    bool hasModified;
}

struct DirectorySnapshot
{
    string directory;
    string error;
    BrowseEntry[] entries;
}

struct BrowseShortcut
{
    string label;
    string path;
}

struct BrowseChoice
{
    bool valid;
    bool overwrite;
    string path;
    string error;
}

struct BrowseHistory
{
    private string[] back;
    private string[] forward;

    void reset()
    {
        back = null;
        forward = null;
    }

    bool canBack() const
    {
        return back.length != 0;
    }

    bool canForward() const
    {
        return forward.length != 0;
    }

    string previous() const
    {
        return back.length == 0 ? null : back[$ - 1];
    }

    string next() const
    {
        return forward.length == 0 ? null : forward[0];
    }

    void record(string from, string to)
    {
        if (from.length == 0 || from == to)
        {
            return;
        }
        back ~= from;
        forward = null;
    }

    string retreat(string current)
    {
        if (back.length == 0)
        {
            return current;
        }
        string previous = back[$ - 1];
        back = back[0 .. $ - 1];
        forward = current ~ forward;
        return previous;
    }

    string advance(string current)
    {
        if (forward.length == 0)
        {
            return current;
        }
        string next = forward[0];
        forward = forward[1 .. $];
        back ~= current;
        return next;
    }
}

enum BrowseNavigation
{
    visit,
    back,
    forward,
    refresh,
}

struct BrowseRead
{
    ulong generation;
    string requested;
    string from;
    BrowseNavigation navigation;
    bool showHidden;
    DirectorySnapshot snapshot;
}

/// Reads one directory. A missing, unreadable, or non-directory path returns an error and no entries.
DirectorySnapshot readDirectoryListing(string rawPath, bool showHidden)
{
    DirectorySnapshot snapshot;
    string path;
    try
    {
        path = absolutePath(buildNormalizedPath(rawPath));
    }
    catch (Exception error)
    {
        snapshot.error = error.msg;
        return snapshot;
    }
    bool link;
    try
    {
        link = isSymlink(path);
    }
    catch (Exception)
    {
    }
    if (link && !exists(path))
    {
        snapshot.error = "That shortcut is broken.";
        return snapshot;
    }
    if (!exists(path))
    {
        snapshot.error = "That path does not exist.";
        return snapshot;
    }
    bool directory;
    try
    {
        directory = isDir(path);
    }
    catch (Exception error)
    {
        snapshot.error = "That path can't be opened: " ~ error.msg;
        return snapshot;
    }
    if (!directory)
    {
        snapshot.error = "That path is not a folder.";
        return snapshot;
    }
    snapshot.directory = path;
    try
    {
        foreach (DirEntry entry; dirEntries(path, SpanMode.shallow, false))
        {
            string name = baseName(entry.name);
            if (name.length == 0 || name == "." || name == "..")
            {
                continue;
            }
            if (!showHidden && entryIsHidden(name, entry.name))
            {
                continue;
            }
            snapshot.entries ~= describeEntry(path, name, entry);
        }
    }
    catch (Exception error)
    {
        snapshot.error = "That folder can't be read: " ~ error.msg;
        snapshot.entries = null;
    }
    return snapshot;
}

BrowseEntry[] sortBrowseEntries(BrowseEntry[] entries, BrowseSortColumn column, bool ascending)
{
    BrowseEntry[] copy = entries.dup;
    sort!((BrowseEntry left, BrowseEntry right) =>
        browseCompare(left, right, column, ascending) < 0)(copy);
    return copy;
}

bool matchesBrowseFilter(string name, const(string)[] extensions)
{
    if (extensions.length == 0)
    {
        return true;
    }
    string actual = extension(name).toLower;
    foreach (candidate; extensions)
    {
        string expected = normalizedExtension(candidate);
        if (expected.length != 0 && actual == expected)
        {
            return true;
        }
    }
    return false;
}

string normalizedExtension(string extensionText)
{
    string text = extensionText.strip.toLower;
    if (text.length == 0 || text == ".*" || text == "*")
    {
        return null;
    }
    if (text[0] != '.')
    {
        text = "." ~ text;
    }
    return text;
}

string browseRowText(const BrowseEntry entry)
{
    string size = entry.directory || !entry.hasSize ? "—" : formatByteSize(entry.size);
    string when = entry.hasModified ? formatModifiedTime(entry.modified) : "";
    return entry.name ~ "  ·  " ~ entry.typeLabel ~ "  ·  " ~ size ~ "  ·  " ~ when;
}

bool isFilesystemRoot(string path)
{
    string absolute = normalizePath(path);
    if (absolute.length == 0)
    {
        return false;
    }
    return dirName(absolute) == absolute;
}

string parentDirectory(string path)
{
    string absolute = normalizePath(path);
    if (absolute.length == 0 || dirName(absolute) == absolute)
    {
        return null;
    }
    return dirName(absolute);
}

string homeDirectory()
{
    version (Windows)
    {
        string home = environment.get("USERPROFILE");
        if (home.length == 0)
        {
            home = environment.get("HOME");
        }
        return home;
    }
    else
    {
        return environment.get("HOME");
    }
}

string browseStartDirectory(string requested, string projectsDirectory)
{
    string candidate = requested.strip;
    if (candidate.length != 0 && pathIsFile(candidate))
    {
        candidate = dirName(candidate);
    }
    if (candidate.length != 0 && !pathIsDirectory(candidate))
    {
        string parent = dirName(candidate);
        if (pathIsDirectory(parent))
        {
            candidate = parent;
        }
        else
        {
            candidate = null;
        }
    }
    if (!pathIsDirectory(candidate))
    {
        candidate = projectsDirectory;
    }
    if (!pathIsDirectory(candidate))
    {
        candidate = homeDirectory();
    }
    if (!pathIsDirectory(candidate))
    {
        candidate = defaultFilesystemRoot();
    }
    string absolute = normalizePath(candidate);
    return absolute.length != 0 ? absolute : defaultFilesystemRoot();
}

BrowseShortcut[] browseShortcuts(string projectRoot)
{
    BrowseShortcut[] shortcuts;
    string home = homeDirectory();
    addShortcut(shortcuts, "Home", home);
    if (home.length != 0)
    {
        addShortcut(shortcuts, "Desktop", buildPath(home, "Desktop"));
        addShortcut(shortcuts, "Documents", buildPath(home, "Documents"));
        addShortcut(shortcuts, "Downloads", buildPath(home, "Downloads"));
    }
    addShortcut(shortcuts, "Project", projectRoot);
    version (Windows)
    {
        foreach (letter; 'A' .. cast(char)('Z' + 1))
        {
            char[3] drive = [letter, ':', '\\'];
            addShortcut(shortcuts, drive[].idup, drive[].idup);
        }
    }
    else
    {
        addShortcut(shortcuts, "Computer", defaultFilesystemRoot());
        addMountedDrives(shortcuts);
    }
    return shortcuts;
}

BrowseChoice chooseBrowseTarget(BrowseMode mode, string directory, string typed,
    const(string)[] extensions)
{
    BrowseChoice choice;
    string current = normalizePath(directory);
    if (current.length == 0 || !pathIsDirectory(current))
    {
        choice.error = "Choose a folder first.";
        return choice;
    }
    string resolved = resolveBrowsePath(current, typed);
    if (resolved.length == 0)
    {
        choice.error = "That path is not valid.";
        return choice;
    }
    final switch (mode)
    {
        case BrowseMode.selectDirectory:
            if (typed.strip.length == 0)
            {
                resolved = current;
            }
            if (pathIsDirectory(resolved))
            {
                choice.valid = true;
                choice.path = resolved;
                return choice;
            }
            if (pathIsFile(resolved))
            {
                choice.error = "Select a folder.";
                return choice;
            }
            if (pathIsDirectory(dirName(resolved)))
            {
                choice.valid = true;
                choice.path = resolved;
                return choice;
            }
            choice.error = "That folder is not available.";
            return choice;
        case BrowseMode.selectFile:
            if (typed.strip.length == 0)
            {
                choice.error = "Select a file.";
                return choice;
            }
            if (!pathIsFile(resolved))
            {
                choice.error = "Select a file.";
                return choice;
            }
            if (!matchesBrowseFilter(baseName(resolved), extensions))
            {
                choice.error = "That file does not match the chosen filter.";
                return choice;
            }
            choice.valid = true;
            choice.path = resolved;
            return choice;
        case BrowseMode.saveFile:
            if (typed.strip.length == 0)
            {
                choice.error = "Enter a file name.";
                return choice;
            }
            string name = baseName(resolved);
            if (extensions.length == 1 && extension(name).length == 0)
            {
                name ~= extensions[0];
                resolved = buildNormalizedPath(dirName(resolved), name);
            }
            if (name.length == 0 || name == "." || name == "..")
            {
                choice.error = "Enter a file name.";
                return choice;
            }
            if (!matchesBrowseFilter(name, extensions))
            {
                choice.error = "That file does not match the chosen filter.";
                return choice;
            }
            if (pathIsDirectory(resolved))
            {
                choice.error = "Enter a file name.";
                return choice;
            }
            if (!pathIsDirectory(dirName(resolved)))
            {
                choice.error = "That folder is not available.";
                return choice;
            }
            choice.valid = true;
            choice.path = resolved;
            choice.overwrite = pathIsFile(resolved);
            return choice;
    }
}

/// Creates `New Folder`, then `New Folder 2`, and so on. Returns the absolute path, or empty on failure.
string createChildDirectory(string parent, out string error)
{
    string directory = normalizePath(parent);
    if (directory.length == 0 || !pathIsDirectory(directory))
    {
        error = "Choose a folder first.";
        return null;
    }
    string path;
    foreach (index; 1 .. 1000)
    {
        string name = index == 1 ? "New Folder" : "New Folder " ~ index.to!string;
        path = buildNormalizedPath(directory, name);
        if (!exists(path))
        {
            break;
        }
        path = null;
    }
    if (path.length == 0)
    {
        error = "Too many new folders already exist here.";
        return null;
    }
    try
    {
        mkdir(path);
    }
    catch (Exception failure)
    {
        error = failure.msg;
        return null;
    }
    return path;
}

/// Delivers directory listings on the Sulfur event loop. The read itself runs on a worker thread.
final class DirectoryReadSession
{
    private sulfur_event_loop* loop;
    private void delegate(BrowseRead read) onRead;
    private Mutex mutex;
    private BrowseRead[] inbox;
    private File readFile;
    private File writeFile;
    private sulfur_event_source source;
    private bool watched;
    private bool closed;
    private Thread[] workers;

    this(sulfur_event_loop* loop, void delegate(BrowseRead read) onRead)
    {
        this.loop = loop;
        this.onRead = onRead;
        mutex = new Mutex();
        if (loop is null)
        {
            return;
        }
        version (Windows)
        {
            watched = sulfur_event_loop_every(loop, 16_000_000, &pollListing,
                cast(void*) this, &source) == SULFUR_STATUS_SUCCESS;
        }
        else
        {
            Pipe channel = pipe();
            readFile = channel.readEnd;
            writeFile = channel.writeEnd;
            int descriptor = readFile.fileno;
            int flags = fcntl(descriptor, F_GETFL);
            if (flags < 0 || fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) < 0)
            {
                closeFiles();
                return;
            }
            if (sulfur_event_loop_add_source(loop, descriptor, SULFUR_EVENT_READABLE, null, &listingReady,
                null, cast(void*) this, &source) != SULFUR_STATUS_SUCCESS)
            {
                closeFiles();
                return;
            }
            watched = true;
        }
    }

    void request(BrowseRead read)
    {
        if (loop is null || !watched)
        {
            read.snapshot = readDirectoryListing(read.requested, read.showHidden);
            if (onRead !is null)
            {
                onRead(read);
            }
            return;
        }
        auto job = new BrowseJob();
        job.session = this;
        job.read = read;
        job.read.requested = read.requested.idup;
        job.read.from = read.from.idup;
        Thread worker = new Thread(&job.run);
        worker.start();
        Thread[] alive = [worker];
        foreach (Thread candidate; workers)
        {
            if (candidate.isRunning)
            {
                alive ~= candidate;
            }
        }
        workers = alive;
    }

    void stop()
    {
        if (mutex !is null)
        {
            synchronized (mutex)
            {
                closed = true;
            }
        }
        if (watched && loop !is null)
        {
            version (Windows)
            {
                cast(void) sulfur_event_loop_cancel_timer(loop, source);
            }
            else
            {
                cast(void) sulfur_event_loop_remove_source(loop, source);
            }
            watched = false;
        }
        closeFiles();
    }

    private void closeFiles()
    {
        if (readFile.isOpen)
        {
            readFile.close();
        }
        if (writeFile.isOpen)
        {
            writeFile.close();
        }
    }

    private void deliver(BrowseRead read)
    {
        if (mutex is null)
        {
            return;
        }
        synchronized (mutex)
        {
            if (closed)
            {
                return;
            }
            inbox ~= read;
        }
        version (Posix)
        {
            byte[1] mark = 1;
            if (write(writeFile.fileno, mark.ptr, 1) < 0)
            {
                return;
            }
        }
    }

    private void drain()
    {
        version (Posix)
        {
            if (readFile.isOpen)
            {
                byte[64] buffer;
                while (true)
                {
                    auto count = read(readFile.fileno, buffer.ptr, buffer.length);
                    if (count > 0)
                    {
                        continue;
                    }
                    if (count < 0 && errno == EINTR)
                    {
                        continue;
                    }
                    break;
                }
            }
        }
        BrowseRead[] ready;
        synchronized (mutex)
        {
            ready = inbox;
            inbox = null;
        }
        foreach (read; ready)
        {
            if (onRead !is null)
            {
                onRead(read);
            }
        }
    }

    private static extern (C) void pollListing(void* user)
    {
        cast(void) listingReady(user, 0);
    }

    private static extern (C) sulfur_status listingReady(void* user, uint readiness)
    {
        try
        {
            (cast(DirectoryReadSession) user).drain();
        }
        catch (Exception error)
        {
            try
            {
                stderr.writeln("bluelava-designer: directory listing: ", error.msg);
            }
            catch (Exception)
            {
            }
        }
        return SULFUR_STATUS_SUCCESS;
    }
}

private final class BrowseJob
{
    DirectoryReadSession session;
    BrowseRead read;

    void run()
    {
        try
        {
            read.snapshot = readDirectoryListing(read.requested, read.showHidden);
        }
        catch (Exception error)
        {
            read.snapshot.error = error.msg;
        }
        session.deliver(read);
    }
}

private BrowseEntry describeEntry(string directory, string name, DirEntry entry)
{
    BrowseEntry described;
    described.name = name;
    described.path = buildNormalizedPath(directory, name);
    bool broken;
    try
    {
        if (entry.isSymlink)
        {
            described.directory = isDir(entry.name);
        }
        else
        {
            described.directory = entry.isDir;
        }
    }
    catch (Exception)
    {
        broken = true;
    }
    if (described.directory)
    {
        described.typeLabel = "Folder";
    }
    else if (broken)
    {
        described.typeLabel = "Link";
    }
    else
    {
        string ext = extension(name);
        described.typeLabel = ext.length == 0 ? "File" : ext;
    }
    if (!described.directory && !broken)
    {
        try
        {
            described.size = getSize(entry.name);
            described.hasSize = true;
        }
        catch (Exception)
        {
        }
    }
    try
    {
        described.modified = entry.timeLastModified;
        described.hasModified = true;
    }
    catch (Exception)
    {
    }
    return described;
}

private bool entryIsHidden(string name, string path)
{
    version (Windows)
    {
        import core.sys.windows.winbase : GetFileAttributesW;
        import core.sys.windows.winnt : FILE_ATTRIBUTE_HIDDEN, INVALID_FILE_ATTRIBUTES;
        import std.utf : toUTF16z;

        uint attributes = GetFileAttributesW(path.toUTF16z);
        if (attributes == INVALID_FILE_ATTRIBUTES)
        {
            return false;
        }
        return (attributes & FILE_ATTRIBUTE_HIDDEN) != 0;
    }
    else
    {
        return name.length != 0 && name[0] == '.';
    }
}

private int browseCompare(const BrowseEntry left, const BrowseEntry right, BrowseSortColumn column,
    bool ascending)
{
    if (left.directory != right.directory)
    {
        return left.directory ? -1 : 1;
    }
    int order;
    final switch (column)
    {
        case BrowseSortColumn.name:
            order = icmp(left.name, right.name);
            break;
        case BrowseSortColumn.type:
            order = icmp(left.typeLabel, right.typeLabel);
            break;
        case BrowseSortColumn.size:
            if (left.size < right.size)
            {
                order = -1;
            }
            else if (left.size > right.size)
            {
                order = 1;
            }
            break;
        case BrowseSortColumn.modified:
            if (left.modified != right.modified)
            {
                order = left.modified < right.modified ? -1 : 1;
            }
            break;
    }
    if (order == 0)
    {
        order = icmp(left.name, right.name);
    }
    if (!ascending)
    {
        order = -order;
    }
    return order;
}

private string formatByteSize(ulong bytes)
{
    if (bytes < 1024)
    {
        return bytes.to!string ~ " B";
    }
    double value = bytes;
    string[] units = ["KB", "MB", "GB", "TB"];
    int unit = -1;
    while (value >= 1024 && unit + 1 < cast(int) units.length)
    {
        value /= 1024;
        ++unit;
    }
    return format("%.1f %s", value, units[unit]);
}

private string formatModifiedTime(SysTime time)
{
    auto local = time.toLocalTime();
    return format("%04d-%02d-%02d %02d:%02d", local.year, cast(int) local.month, local.day,
        local.hour, local.minute);
}

private string normalizePath(string path)
{
    if (path.length == 0)
    {
        return null;
    }
    try
    {
        return absolutePath(buildNormalizedPath(path));
    }
    catch (Exception)
    {
        return null;
    }
}

private string resolveBrowsePath(string directory, string typed)
{
    string text = typed.strip;
    if (text.length == 0)
    {
        return directory;
    }
    try
    {
        if (isAbsolute(text))
        {
            return absolutePath(buildNormalizedPath(text));
        }
        return absolutePath(buildNormalizedPath(directory, text));
    }
    catch (Exception)
    {
        return null;
    }
}

private bool pathIsDirectory(string path)
{
    if (path.length == 0)
    {
        return false;
    }
    try
    {
        return exists(path) && isDir(path);
    }
    catch (Exception)
    {
        return false;
    }
}

private bool pathIsFile(string path)
{
    if (path.length == 0)
    {
        return false;
    }
    try
    {
        return exists(path) && isFile(path);
    }
    catch (Exception)
    {
        return false;
    }
}

private string defaultFilesystemRoot()
{
    version (Windows)
    {
        foreach (letter; 'A' .. cast(char)('Z' + 1))
        {
            char[3] drive = [letter, ':', '\\'];
            if (pathIsDirectory(drive[].idup))
            {
                return drive[].idup;
            }
        }
        return "C:\\";
    }
    else
    {
        return "/";
    }
}

private void addShortcut(ref BrowseShortcut[] shortcuts, string label, string path)
{
    if (!pathIsDirectory(path))
    {
        return;
    }
    string absolute = normalizePath(path);
    if (absolute.length == 0)
    {
        return;
    }
    foreach (shortcut; shortcuts)
    {
        if (shortcut.path == absolute)
        {
            return;
        }
    }
    string shown = label.length != 0 ? label : absolute;
    foreach (shortcut; shortcuts)
    {
        if (shortcut.label == shown)
        {
            shown = absolute;
            break;
        }
    }
    shortcuts ~= BrowseShortcut(shown, absolute);
}

private void addMountedDrives(ref BrowseShortcut[] shortcuts)
{
    version (linux)
    {
        string text;
        try
        {
            text = readText("/proc/mounts");
        }
        catch (Exception)
        {
            return;
        }
        foreach (line; splitLines(text))
        {
            string[] fields = split(line, " ");
            if (fields.length < 3 || isPseudoFilesystem(fields[2]))
            {
                continue;
            }
            string mount = unescapeMount(fields[1]);
            if (mount.length == 0 || isFilesystemRoot(mount))
            {
                continue;
            }
            string label = baseName(mount);
            addShortcut(shortcuts, label.length != 0 ? label : mount, mount);
        }
    }
}

private bool isPseudoFilesystem(string type)
{
    switch (type)
    {
        case "proc", "sysfs", "devtmpfs", "devpts", "tmpfs", "cgroup", "cgroup2", "securityfs",
            "pstore", "bpf", "tracefs", "debugfs", "configfs", "fusectl", "mqueue", "hugetlbfs",
            "autofs", "binfmt_misc", "nsfs", "ramfs", "efivarfs", "overlay", "squashfs",
            "rpc_pipefs", "nfsd":
            return true;
        default:
            return false;
    }
}

private string unescapeMount(string text)
{
    auto result = appender!string();
    for (size_t index = 0; index < text.length; ++index)
    {
        if (text[index] == '\\' && index + 3 < text.length)
        {
            int value;
            bool octal = true;
            foreach (digit; text[index + 1 .. index + 4])
            {
                if (digit < '0' || digit > '7')
                {
                    octal = false;
                    break;
                }
                value = value * 8 + (digit - '0');
            }
            if (octal)
            {
                result.put(cast(char) value);
                index += 3;
                continue;
            }
        }
        result.put(text[index]);
    }
    return result.data;
}
