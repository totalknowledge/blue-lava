// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.native_modules_test;

version (Windows)
{
    private enum nativeFixtureName = "native_module_test.dll";
}
else
{
    private enum nativeFixtureName = "native_module_test.so";
}

import bluelava.core.context : EngineConfig, EngineContext;
import bluelava.core.domain : Domain, DomainConfig, DomainStatus, DomainStepMode;
import bluelava.core.module_descriptors : ModuleRegistrationStatus;
import bluelava.core.module_registry : ModuleActivationStatus;
import bluelava.core.native_modules;
import bluelava.core.types : PropertyValue, PropertyValueKind, TypeRegistrationStatus;
import core.stdc.stdlib : getenv;
import std.file : exists, read;

/// The test's native module: a runfile, which a manifest names on Windows PCs without symbolic links.
package string locateNativeTestSharedObject()
{
    string nativePath = nativeFixtureName;
    const(char)* testSrcdir = getenv("TEST_SRCDIR");
    const(char)* testWorkspace = getenv("TEST_WORKSPACE");
    if (testSrcdir !is null && testWorkspace !is null)
    {
        import core.stdc.string : strlen;
        string srcdir = testSrcdir[0 .. strlen(testSrcdir)].idup;
        string workspace = testWorkspace[0 .. strlen(testWorkspace)].idup;
        nativePath = srcdir ~ "/" ~ workspace ~ "/" ~ nativeFixtureName;
    }
    const(char)* manifest = getenv("RUNFILES_MANIFEST_FILE");
    if (!exists(nativePath) && manifest !is null)
    {
        import std.algorithm.searching : startsWith;
        import std.file : readText;
        import std.string : fromStringz, lineSplitter;

        enum entry = "_main/" ~ nativeFixtureName ~ " ";
        foreach (line; readText(manifest.fromStringz).lineSplitter)
        {
            if (line.startsWith(entry))
            {
                return line[entry.length .. $];
            }
        }
    }
    return nativePath;
}

unittest
{
    NativeLibrary missing = new NativeLibrary("bazel-bin/native-module-that-does-not-exist.so");
    string missingError;
    assert(!missing.load(missingError));
    assert(missingError.length != 0);

    string nativePath = locateNativeTestSharedObject();
    NativeLibrary native = new NativeLibrary(nativePath);
    string loadError;
    if (!native.load(loadError))
    {
        native = new NativeLibrary("bazel-bin/" ~ nativeFixtureName);
        assert(native.load(loadError), loadError);
    }
    assert(native.moduleDescriptor() !is null);
    assert(native.moduleDescriptor().structure_size == bluelava_module_descriptor.sizeof);

    native.retain();
    string unloadError;
    assert(!native.release(unloadError));
    assert(native.isLoaded());
    assert(native.release(unloadError));
    assert(!native.isLoaded());
}

unittest
{
    string nativePath = locateNativeTestSharedObject();
    if (!exists(nativePath))
    {
        nativePath = "bazel-bin/" ~ nativeFixtureName;
    }
    immutable(ubyte)[] soBytes = cast(immutable(ubyte)[]) read(nativePath);
    assert(soBytes.length != 0);

    EngineContext context = EngineContext.create(EngineConfig.init);
    assert(context !is null);

    NativeLibrary memoryLib = new NativeLibrary();
    string loadError;
    assert(memoryLib.loadFromBytes(soBytes, "bluelava.test.native-c", loadError), loadError);
    assert(memoryLib.registerWith(context.modules(), context.types(), true) ==
        ModuleRegistrationStatus.success);

    assert(context.modules().activateModule("bluelava.test.native-c") ==
        ModuleActivationStatus.success);
    assert(context.modules().executeActiveModules(25));

    align(8) long counterStorage = 12;
    PropertyValue propVal;
    assert(context.types().getProperty("bluelava.test.native-c.counter",
        &counterStorage, "counter", propVal) == TypeRegistrationStatus.success);
    assert(propVal.kind == PropertyValueKind.signedInteger);
    assert(propVal.signedValue == 12);

    propVal.signedValue = 77;
    assert(context.types().setProperty("bluelava.test.native-c.counter",
        &counterStorage, "counter", propVal) == TypeRegistrationStatus.success);
    assert(counterStorage == 77);

    DomainConfig domCfg;
    domCfg.identifier = "bluelava.test.native-domain";
    domCfg.name = "Native Domain";
    domCfg.description = "Exercises native C domain callbacks";
    domCfg.stepMode = DomainStepMode.manual;
    Domain domain;
    assert(context.domains().create(domCfg, domain) == DomainStatus.success);
    assert(domain.start() == DomainStatus.success);
    assert(domain.moduleStateValue("bluelava.test.native-c") !is null);
    assert(*(cast(ulong*) domain.moduleStateValue("bluelava.test.native-c")) == 101);

    assert(domain.advanceManual(10) == 10);
    assert(*(cast(ulong*) domain.moduleStateValue("bluelava.test.native-c")) == 111);
    assert(domain.pause() == DomainStatus.success);
    assert(domain.resume() == DomainStatus.success);
    assert(domain.stop() == DomainStatus.success);
    assert(domain.moduleStateValue("bluelava.test.native-c") is null);

    assert(context.modules().deactivateModule("bluelava.test.native-c") ==
        ModuleActivationStatus.success);
    assert(!memoryLib.isLoaded());
    context.destroy();
}
