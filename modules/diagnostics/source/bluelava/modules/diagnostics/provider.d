// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.diagnostics.provider;

import bluelava.core.configuration : settingGraphicsPresentationMode, settingGraphicsVsync,
    settingRuntimeFrameRateLimit;
import bluelava.core.context : EngineContext;
import bluelava.core.module_descriptors;
import bluelava.core.scripting;
import bluelava.core.types : PropertyValue, PropertyValueKind;
import bluelava.modules.diagnostics.api;
import bluelava.modules.window.api : WindowCapability, WindowPresentationInfo, windowCapability;
import bluelava.sulfur.native;
import std.algorithm.searching : canFind;
import std.array : appender;
import std.conv : to;
import std.file : exists, mkdirRecurse, write;
import std.json : JSONValue;
import std.path : baseName, buildPath, dirName;
import std.process : environment, execute;
import std.string : fromStringz, indexOf, strip, toLower;
import core.stdc.string : memcpy;

enum diagnosticsModuleIdentifier = "bluelava.diagnostics.host";

ModuleDescriptor diagnosticsModuleDescriptor(EngineContext context)
{
    ModuleDescriptor descriptor;
    descriptor.identifier = diagnosticsModuleIdentifier;
    descriptor.displayName = "Host Diagnostics";
    descriptor.description = "System information and profiler report export";
    descriptor.semanticVersion = ModuleVersion(1, 0, 0);
    descriptor.providedCapabilities = [diagnosticsCapability];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.sharedEnvironment];
    descriptor.instanceFactory = () => new DiagnosticsModule(context);
    return descriptor;
}

final class DiagnosticsModule : EngineModule, ModuleLifecycle, DiagnosticsCapability, ScriptBindingProvider
{
    private EngineContext engine;

    this(EngineContext engine)
    {
        this.engine = engine;
    }

    bool initializeModule()
    {
        return true;
    }

    bool startModule()
    {
        return true;
    }

    bool executeModule(ulong)
    {
        return true;
    }

    void shutdownModule()
    {
    }

    void destroyModule()
    {
    }

    ScriptBindings scriptBindings(const ScriptingConfig)
    {
        ScriptFunction info = ScriptFunction(ScriptApiSurface.core, "diagnostics_system_info",
            new ScriptSignature([], SULFUR_EMBED_STRING),
            &scriptCallTrampoline!(DiagnosticsModule, "scriptSystemInfo", "diagnostics_system_info"),
            cast(void*) this);
        info.namedSurface = diagnosticsSurface;
        ScriptFunction exportReport = ScriptFunction(ScriptApiSurface.core, "diagnostics_export_report_as",
            new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_STRING], SULFUR_EMBED_STRING),
            &scriptCallTrampoline!(DiagnosticsModule, "scriptExportReportAs",
                "diagnostics_export_report_as"),
            cast(void*) this);
        exportReport.namedSurface = diagnosticsSurface;
        return ScriptBindings([info, exportReport]);
    }

    string systemInfo()
    {
        JSONValue root;
        root["host"] = hostInfo();
        root["motherboard"] = motherboardInfo();
        root["cpu"] = cpuInfo();
        root["memory"] = memoryInfo();
        root["display"] = displayInfo();
        root["vulkanDevices"] = vulkanDevices();
        return root.toString();
    }

    string exportReportAs(string suggestedName, string contents)
    {
        string name = safeReportName(suggestedName);
        if (name.length == 0)
        {
            return null;
        }
        string destination = chooseSavePath(name);
        if (destination.length == 0)
        {
            return null;
        }
        try
        {
            string directory = dirName(destination);
            if (directory.length != 0 && directory != "." && !exists(directory))
            {
                mkdirRecurse(directory);
            }
            write(destination, contents);
            return destination;
        }
        catch (Exception)
        {
            return null;
        }
    }

    sulfur_status scriptSystemInfo(ref ScriptCall call)
    {
        if (!call.expectArguments(0))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return returnRetainedString(call, systemInfo());
    }

    sulfur_status scriptExportReportAs(ref ScriptCall call)
    {
        string suggestedName;
        string contents;
        if (!call.expectArguments(2) || !call.text(0, suggestedName) || !call.text(1, contents))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return returnRetainedString(call, exportReportAs(suggestedName, contents));
    }

    private JSONValue displayInfo()
    {
        JSONValue display;
        uint width, height;
        bool fullscreen, maximized;
        double scale;
        WindowCapability window = engine is null ? null :
            cast(WindowCapability) engine.modules().capabilityProvider(windowCapability);
        if (window !is null && window.windowInfo(width, height, fullscreen, maximized, scale))
        {
            display["width"] = width;
            display["height"] = height;
            display["fullscreen"] = fullscreen;
            display["mode"] = fullscreen ? "fullscreen" : (maximized ? "maximized" : "windowed");
        }

        bool vsync = true;
        string presentation = "default";
        double frameRateLimit = 0;
        if (engine !is null && engine.configuration() !is null)
        {
            PropertyValue value;
            if (engine.configuration().get(settingGraphicsVsync, value) &&
                value.kind == PropertyValueKind.boolean)
            {
                vsync = value.booleanValue;
            }
            if (engine.configuration().get(settingGraphicsPresentationMode, value) &&
                value.kind == PropertyValueKind.string && value.stringValue.length != 0)
            {
                presentation = value.stringValue;
            }
            if (engine.configuration().get(settingRuntimeFrameRateLimit, value))
            {
                if (value.kind == PropertyValueKind.floatingPoint)
                {
                    frameRateLimit = value.floatingValue;
                }
                else if (value.kind == PropertyValueKind.signedInteger)
                {
                    frameRateLimit = value.signedValue;
                }
                else if (value.kind == PropertyValueKind.unsignedInteger)
                {
                    frameRateLimit = value.unsignedValue;
                }
            }
        }
        if (window !is null)
        {
            WindowPresentationInfo presentationInfo;
            if (window.presentationInfo(presentationInfo))
            {
                vsync = presentationInfo.requested == presentationInfo.requested.vsync;
            }
        }
        display["vsync"] = vsync;
        display["presentationMode"] = presentation;
        display["frameRateLimit"] = frameRateLimit;
        return display;
    }
}

package string collectSystemInfoJson()
{
    JSONValue root;
    root["host"] = hostInfo();
    root["motherboard"] = motherboardInfo();
    root["cpu"] = cpuInfo();
    root["memory"] = memoryInfo();
    root["vulkanDevices"] = vulkanDevices();
    return root.toString();
}

private sulfur_status returnRetainedString(ref ScriptCall call, string value)
{
    if (call.result is null)
    {
        return SULFUR_STATUS_SUCCESS;
    }
    sulfur_embed_value borrowed;
    borrowed.kind = SULFUR_EMBED_STRING;
    borrowed.as.string.data = value.length == 0 ? "".ptr : value.ptr;
    borrowed.as.string.size = value.length;
    *call.result = sulfur_embed_value.init;
    return sulfur_embed_value_retain(&borrowed, call.result);
}

private string safeReportName(string suggestedName)
{
    string name = baseName(suggestedName.strip);
    if (name.length == 0 || name == "." || name == ".." || name.canFind("..") ||
        name.canFind('/') || name.canFind('\\') || name.canFind(':'))
    {
        return "profiler-report.json";
    }
    return name;
}

private string chooseSavePath(string suggestedName)
{
    version (Windows)
    {
        string chosen = windowsSavePath(suggestedName);
        if (chosen.length != 0)
        {
            return chosen;
        }
        return null;
    }
    else
    {
        try
        {
            auto zenity = execute(["zenity", "--file-selection", "--save", "--confirm-overwrite",
                "--filename=" ~ suggestedName]);
            if (zenity.status == 0)
            {
                string path = zenity.output.strip;
                if (path.length != 0)
                {
                    return path;
                }
            }
            if (zenity.status == 1)
            {
                return null;
            }
        }
        catch (Exception)
        {
        }
        try
        {
            auto kdialog = execute(["kdialog", "--getsavefilename", suggestedName, "*.json"]);
            if (kdialog.status == 0)
            {
                string path = kdialog.output.strip;
                if (path.length != 0)
                {
                    return path;
                }
            }
            if (kdialog.status == 1)
            {
                return null;
            }
        }
        catch (Exception)
        {
        }
        string home = environment.get("HOME", "");
        if (home.length == 0)
        {
            home = ".";
        }
        return buildPath(home, suggestedName);
    }
}

private JSONValue hostInfo()
{
    JSONValue host;
    version (Windows)
    {
        host["os"] = "Windows";
        host["kernel"] = windowsKernel();
    }
    else version (linux)
    {
        host["os"] = "Linux";
        host["kernel"] = linuxKernel();
    }
    else
    {
        host["os"] = "unknown";
        host["kernel"] = "";
    }
    version (X86_64)
    {
        host["arch"] = "x86_64";
    }
    else version (AArch64)
    {
        host["arch"] = "aarch64";
    }
    else
    {
        host["arch"] = "unknown";
    }
    return host;
}

private JSONValue motherboardInfo()
{
    JSONValue board;
    version (Windows)
    {
        board["vendor"] = windowsRegistryString(
            `HARDWARE\DESCRIPTION\System\BIOS`, "BaseBoardManufacturer");
        board["name"] = windowsRegistryString(
            `HARDWARE\DESCRIPTION\System\BIOS`, "BaseBoardProduct");
        board["version"] = windowsRegistryString(
            `HARDWARE\DESCRIPTION\System\BIOS`, "BaseBoardVersion");
    }
    else version (linux)
    {
        board["vendor"] = readTrimmedFile("/sys/class/dmi/id/board_vendor");
        board["name"] = readTrimmedFile("/sys/class/dmi/id/board_name");
        board["version"] = readTrimmedFile("/sys/class/dmi/id/board_version");
    }
    else
    {
        board["vendor"] = "";
        board["name"] = "";
        board["version"] = "";
    }
    return board;
}

private JSONValue cpuInfo()
{
    JSONValue cpu;
    version (Windows)
    {
        cpu["model"] = windowsRegistryString(
            `HARDWARE\DESCRIPTION\System\CentralProcessor\0`, "ProcessorNameString").strip;
        cpu["logicalThreads"] = windowsLogicalThreads();
        cpu["physicalCores"] = windowsPhysicalCores();
    }
    else version (linux)
    {
        cpu["model"] = linuxCpuModel();
        cpu["logicalThreads"] = linuxLogicalThreads();
        cpu["physicalCores"] = linuxPhysicalCores();
    }
    else
    {
        cpu["model"] = "";
        cpu["logicalThreads"] = 0;
        cpu["physicalCores"] = 0;
    }
    return cpu;
}

private JSONValue memoryInfo()
{
    JSONValue memory;
    ulong totalBytes, availableBytes;
    uint speedMTs;
    string speedStatus = "unavailable";
    version (Windows)
    {
        windowsMemory(totalBytes, availableBytes);
        speedMTs = windowsMemorySpeed();
        if (speedMTs != 0)
        {
            speedStatus = "ok";
        }
    }
    else version (linux)
    {
        linuxMemory(totalBytes, availableBytes);
        speedMTs = linuxMemorySpeed();
        if (speedMTs != 0)
        {
            speedStatus = "ok";
        }
    }
    memory["totalBytes"] = totalBytes;
    memory["availableBytes"] = availableBytes;
    memory["speedMTs"] = speedMTs;
    memory["speedStatus"] = speedStatus;
    return memory;
}

private JSONValue[] vulkanDevices()
{
    JSONValue[] devices;
    foreach (device; enumerateVulkanDevices())
    {
        JSONValue item;
        item["name"] = device.name;
        item["type"] = device.type;
        item["totalDeviceLocalBytes"] = device.totalDeviceLocalBytes;
        item["apiVersion"] = device.apiVersion;
        item["driverInfo"] = device.driverInfo;
        item["driverName"] = device.driverName;
        devices ~= item;
    }
    return devices;
}

private struct VulkanDeviceInfo
{
    string name;
    string type;
    ulong totalDeviceLocalBytes;
    string apiVersion;
    string driverInfo;
    string driverName;
}

private string vulkanTypeName(uint type)
{
    switch (type)
    {
    case 1: return "integrated";
    case 2: return "discrete";
    case 3: return "virtual";
    case 4: return "cpu";
    default: return "other";
    }
}

private string formatApiVersion(uint apiVersion)
{
    uint major = apiVersion >> 22;
    uint minor = (apiVersion >> 12) & 0x3ff;
    uint patch = apiVersion & 0xfff;
    return major.to!string ~ "." ~ minor.to!string ~ "." ~ patch.to!string;
}

private VulkanDeviceInfo[] enumerateVulkanDevices()
{
    VulkanDeviceInfo[] devices;
    VulkanApi api;
    if (!api.open())
    {
        return devices;
    }
    scope (exit) api.close();

    VkApplicationInfo app;
    app.sType = 0;
    app.pApplicationName = "Blue Lava";
    app.applicationVersion = 1;
    app.pEngineName = "Blue Lava";
    app.engineVersion = 1;
    app.apiVersion = (1 << 22);
    VkInstanceCreateInfo create;
    create.sType = 1;
    create.pApplicationInfo = &app;
    VkInstance instance;
    if (api.createInstance(&create, null, &instance) != 0 || instance is null)
    {
        return devices;
    }
    scope (exit) api.destroyInstance(instance, null);

    uint count;
    if (api.enumeratePhysicalDevices(instance, &count, null) != 0 || count == 0)
    {
        return devices;
    }
    auto handles = new VkPhysicalDevice[count];
    if (api.enumeratePhysicalDevices(instance, &count, handles.ptr) != 0)
    {
        return devices;
    }
    foreach (handle; handles[0 .. count])
    {
        align(8) ubyte[2048] properties = 0;
        api.getPhysicalDeviceProperties(handle, properties.ptr);
        VulkanDeviceInfo device;
        uint apiVersion = readU32(properties.ptr, 0);
        uint driverVersion = readU32(properties.ptr, 4);
        uint deviceType = readU32(properties.ptr, 16);
        device.name = fromCString(properties.ptr + 20, 256);
        device.type = vulkanTypeName(deviceType);
        device.apiVersion = formatApiVersion(apiVersion);
        device.driverInfo = "driver " ~ driverVersion.to!string;
        device.totalDeviceLocalBytes = deviceLocalBytes(api, handle);
        devices ~= device;
    }
    return devices;
}

private ulong deviceLocalBytes(ref VulkanApi api, VkPhysicalDevice device)
{
    align(8) ubyte[1024] memory = 0;
    api.getPhysicalDeviceMemoryProperties(device, memory.ptr);
    uint heapCount = readU32(memory.ptr, 4 + 32 * 8);
    if (heapCount > 16)
    {
        heapCount = 16;
    }
    ulong total;
    size_t heapOffset = 4 + 32 * 8 + 4;
    foreach (i; 0 .. heapCount)
    {
        size_t offset = heapOffset + i * 16;
        ulong size = readU64(memory.ptr, offset);
        uint flags = readU32(memory.ptr, offset + 8);
        if ((flags & 1) != 0)
        {
            total += size;
        }
    }
    return total;
}

private uint readU32(const(void)* data, size_t offset)
{
    uint value;
    memcpy(&value, cast(const(ubyte)*) data + offset, value.sizeof);
    return value;
}

private ulong readU64(const(void)* data, size_t offset)
{
    ulong value;
    memcpy(&value, cast(const(ubyte)*) data + offset, value.sizeof);
    return value;
}

private string fromCString(const(void)* data, size_t maxLength)
{
    const(char)* text = cast(const(char)*) data;
    size_t length;
    while (length < maxLength && text[length] != '\0')
    {
        ++length;
    }
    return text[0 .. length].idup;
}

private alias VkInstance = void*;
private alias VkPhysicalDevice = void*;
private alias VkAllocationCallbacks = void;

private struct VkApplicationInfo
{
    uint sType;
    const(void)* pNext;
    const(char)* pApplicationName;
    uint applicationVersion;
    const(char)* pEngineName;
    uint engineVersion;
    uint apiVersion;
}

private struct VkInstanceCreateInfo
{
    uint sType;
    const(void)* pNext;
    uint flags;
    const(VkApplicationInfo)* pApplicationInfo;
    uint enabledLayerCount;
    const(char*)* ppEnabledLayerNames;
    uint enabledExtensionCount;
    const(char*)* ppEnabledExtensionNames;
}

private struct VulkanApi
{
    void* library;
    extern (C) int function(const(VkInstanceCreateInfo)*, const(VkAllocationCallbacks)*, VkInstance*) createInstance;
    extern (C) void function(VkInstance, const(VkAllocationCallbacks)*) destroyInstance;
    extern (C) int function(VkInstance, uint*, VkPhysicalDevice*) enumeratePhysicalDevices;
    extern (C) void function(VkPhysicalDevice, void*) getPhysicalDeviceProperties;
    extern (C) void function(VkPhysicalDevice, void*) getPhysicalDeviceMemoryProperties;

    bool open()
    {
        version (Windows)
        {
            import core.sys.windows.windows : GetProcAddress, LoadLibraryA;
            library = LoadLibraryA("vulkan-1.dll");
            if (library is null)
            {
                return false;
            }
            createInstance = cast(typeof(createInstance)) GetProcAddress(library, "vkCreateInstance");
            destroyInstance = cast(typeof(destroyInstance)) GetProcAddress(library, "vkDestroyInstance");
            enumeratePhysicalDevices = cast(typeof(enumeratePhysicalDevices))
                GetProcAddress(library, "vkEnumeratePhysicalDevices");
            getPhysicalDeviceProperties = cast(typeof(getPhysicalDeviceProperties))
                GetProcAddress(library, "vkGetPhysicalDeviceProperties");
            getPhysicalDeviceMemoryProperties = cast(typeof(getPhysicalDeviceMemoryProperties))
                GetProcAddress(library, "vkGetPhysicalDeviceMemoryProperties");
        }
        else
        {
            import core.sys.posix.dlfcn : RTLD_NOW, dlopen, dlsym;
            library = dlopen("libvulkan.so.1", RTLD_NOW);
            if (library is null)
            {
                library = dlopen("libvulkan.so", RTLD_NOW);
            }
            if (library is null)
            {
                return false;
            }
            createInstance = cast(typeof(createInstance)) dlsym(library, "vkCreateInstance");
            destroyInstance = cast(typeof(destroyInstance)) dlsym(library, "vkDestroyInstance");
            enumeratePhysicalDevices = cast(typeof(enumeratePhysicalDevices))
                dlsym(library, "vkEnumeratePhysicalDevices");
            getPhysicalDeviceProperties = cast(typeof(getPhysicalDeviceProperties))
                dlsym(library, "vkGetPhysicalDeviceProperties");
            getPhysicalDeviceMemoryProperties = cast(typeof(getPhysicalDeviceMemoryProperties))
                dlsym(library, "vkGetPhysicalDeviceMemoryProperties");
        }
        return createInstance !is null && destroyInstance !is null &&
            enumeratePhysicalDevices !is null && getPhysicalDeviceProperties !is null &&
            getPhysicalDeviceMemoryProperties !is null;
    }

    void close()
    {
        if (library is null)
        {
            return;
        }
        version (Windows)
        {
            import core.sys.windows.windows : FreeLibrary;
            FreeLibrary(library);
        }
        else
        {
            import core.sys.posix.dlfcn : dlclose;
            dlclose(library);
        }
        library = null;
    }
}

version (Windows)
{
    import core.sys.windows.windows;
    import std.windows.registry : Registry;
    pragma(lib, "comdlg32");

    private string windowsRegistryString(string path, string name)
    {
        try
        {
            return Registry.localMachine.getKey(path).getValue(name).value_SZ;
        }
        catch (Exception)
        {
            return "";
        }
    }

    private string windowsKernel()
    {
        string product = windowsRegistryString(`SOFTWARE\Microsoft\Windows NT\CurrentVersion`,
            "ProductName");
        string build = windowsRegistryString(`SOFTWARE\Microsoft\Windows NT\CurrentVersion`,
            "CurrentBuild");
        string display = windowsRegistryString(`SOFTWARE\Microsoft\Windows NT\CurrentVersion`,
            "DisplayVersion");
        auto text = appender!string;
        if (product.length != 0)
        {
            text ~= product;
        }
        if (display.length != 0)
        {
            if (text.data.length != 0) text ~= " ";
            text ~= display;
        }
        if (build.length != 0)
        {
            if (text.data.length != 0) text ~= " ";
            text ~= "(build " ~ build ~ ")";
        }
        return text.data;
    }

    private uint windowsLogicalThreads()
    {
        SYSTEM_INFO info;
        GetSystemInfo(&info);
        return info.dwNumberOfProcessors;
    }

    private uint windowsPhysicalCores()
    {
        return windowsLogicalThreads();
    }

    private void windowsMemory(out ulong totalBytes, out ulong availableBytes)
    {
        MEMORYSTATUSEX status;
        status.dwLength = MEMORYSTATUSEX.sizeof;
        if (GlobalMemoryStatusEx(&status))
        {
            totalBytes = status.ullTotalPhys;
            availableBytes = status.ullAvailPhys;
        }
    }

    private uint windowsMemorySpeed()
    {
        return 0;
    }

    private string windowsSavePath(string suggestedName)
    {
        wchar[260] file = 0;
        wstring initial = suggestedName.to!wstring;
        size_t copy = initial.length < file.length - 1 ? initial.length : file.length - 1;
        file[0 .. copy] = initial[0 .. copy];
        OPENFILENAMEW ofn;
        ofn.lStructSize = OPENFILENAMEW.sizeof;
        ofn.lpstrFile = file.ptr;
        ofn.nMaxFile = cast(DWORD) file.length;
        ofn.lpstrFilter = "JSON files\0*.json\0All files\0*.*\0"w.ptr;
        ofn.nFilterIndex = 1;
        ofn.lpstrDefExt = "json"w.ptr;
        ofn.Flags = OFN_OVERWRITEPROMPT | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR;
        if (!GetSaveFileNameW(&ofn))
        {
            return null;
        }
        size_t length;
        while (length < file.length && file[length] != 0)
        {
            ++length;
        }
        return file[0 .. length].to!string;
    }
}

version (linux)
{
    import std.file : readText;

    private string readTrimmedFile(string path)
    {
        try
        {
            return readText(path).strip;
        }
        catch (Exception)
        {
            return "";
        }
    }

    private string linuxKernel()
    {
        try
        {
            auto uname = execute(["uname", "-sr"]);
            if (uname.status == 0)
            {
                return uname.output.strip;
            }
        }
        catch (Exception)
        {
        }
        return readTrimmedFile("/proc/sys/kernel/osrelease");
    }

    private string linuxCpuModel()
    {
        try
        {
            foreach (line; readText("/proc/cpuinfo").lineSplitter)
            {
                if (line.startsWith("model name") || line.startsWith("Hardware"))
                {
                    ptrdiff_t separator = line.indexOf(':');
                    if (separator >= 0)
                    {
                        return line[separator + 1 .. $].strip;
                    }
                }
            }
        }
        catch (Exception)
        {
        }
        return "";
    }

    private uint linuxLogicalThreads()
    {
        uint count;
        try
        {
            foreach (line; readText("/proc/cpuinfo").lineSplitter)
            {
                if (line.startsWith("processor"))
                {
                    ++count;
                }
            }
        }
        catch (Exception)
        {
        }
        return count;
    }

    private uint linuxPhysicalCores()
    {
        return linuxLogicalThreads();
    }

    private void linuxMemory(out ulong totalBytes, out ulong availableBytes)
    {
        try
        {
            foreach (line; readText("/proc/meminfo").lineSplitter)
            {
                ulong kib;
                if (parseMeminfo(line, "MemTotal:", kib))
                {
                    totalBytes = kib * 1024;
                }
                else if (parseMeminfo(line, "MemAvailable:", kib))
                {
                    availableBytes = kib * 1024;
                }
            }
        }
        catch (Exception)
        {
        }
    }

    private bool parseMeminfo(string line, string key, out ulong kib)
    {
        if (!line.startsWith(key))
        {
            return false;
        }
        string rest = line[key.length .. $].strip;
        if (rest.endsWith(" kB"))
        {
            rest = rest[0 .. $ - 3].strip;
        }
        try
        {
            kib = rest.to!ulong;
            return true;
        }
        catch (Exception)
        {
            return false;
        }
    }

    private uint linuxMemorySpeed()
    {
        return 0;
    }
}

version (linux)
{
    import std.string : endsWith, lineSplitter, startsWith;
}
else
{
    import std.string : lineSplitter, startsWith;
}
