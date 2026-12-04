// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.native_host;

public import bluelava_bindings;
import bluelava.core.component : ComponentStatus;
import bluelava.core.domain : Domain;
import bluelava.core.module_descriptors : BlueLavaEngineVersion, DomainModule,
    EngineModule, ModuleLifecycle, ModuleVersion;
import bluelava.core.module_registry : ModuleRegistry;
import bluelava.core.native_modules : NativeLibrary;
import bluelava.core.type_registry : TypeRegistry;
import bluelava.core.types : TypeRegistrationStatus, fromCString;

package final class NativeHostBridge
{
    ModuleRegistry modules;
    TypeRegistry types;

    this(ModuleRegistry moduleRegistry, TypeRegistry typeRegistry)
    {
        modules = moduleRegistry;
        types = typeRegistry;
    }
}

package void populateNativeModuleHost(ref bluelava_module_host host,
    NativeHostBridge bridge)
{
    host.structure_size = bluelava_module_host.sizeof;
    host.host_context = cast(void*) bridge;
    host.get_engine_version = &hostGetEngineVersion;
    host.get_execution_environment = &hostGetExecutionEnvironment;
    host.set_domain_state = &hostSetDomainState;
    host.get_domain_state = &hostGetDomainState;
    host.release_domain_state = &hostReleaseDomainState;
    host.register_type = &hostRegisterType;
    host.unregister_type = &hostUnregisterType;
    host.attach_component = &hostAttachComponent;
    host.get_component = &hostGetComponent;
    host.remove_component = &hostRemoveComponent;
}

extern(C) private bluelava_module_version hostGetEngineVersion(void* rawContext)
{
    bluelava_module_version ver = {
        BlueLavaEngineVersion.major,
        BlueLavaEngineVersion.minor,
        BlueLavaEngineVersion.patch,
    };
    try
    {
        NativeHostBridge bridge = cast(NativeHostBridge) rawContext;
        if (bridge !is null && bridge.modules !is null)
        {
            ModuleVersion actual = bridge.modules.actualEngineVersion();
            ver.major = actual.major;
            ver.minor = actual.minor;
            ver.patch = actual.patch;
        }
    }
    catch (Exception)
    {
    }
    return ver;
}

extern(C) private uint hostGetExecutionEnvironment(void* rawContext)
{
    try
    {
        NativeHostBridge bridge = cast(NativeHostBridge) rawContext;
        if (bridge !is null && bridge.modules !is null)
        {
            return 1u << cast(uint) bridge.modules.actualExecutionEnvironment();
        }
    }
    catch (Exception)
    {
    }
    return BLUELAVA_MODULE_ENV_HEADLESS;
}

extern(C) private bluelava_module_status hostSetDomainState(void* rawContext,
    void* rawDomain, const(char)* moduleIdentifier, void* state)
{
    (cast(void) rawContext);
    if (rawDomain is null || moduleIdentifier is null)
    {
        return BLUELAVA_MODULE_STATUS_INVALID_ARGUMENT;
    }
    try
    {
        Domain domain = cast(Domain) rawDomain;
        string id = fromCString(moduleIdentifier);
        if (id.length == 0)
        {
            return BLUELAVA_MODULE_STATUS_INVALID_ARGUMENT;
        }
        domain.setModuleStateValue(id, state);
        return BLUELAVA_MODULE_STATUS_SUCCESS;
    }
    catch (Exception)
    {
        return BLUELAVA_MODULE_STATUS_RUNTIME_FAILURE;
    }
}

extern(C) private void* hostGetDomainState(void* rawContext,
    void* rawDomain, const(char)* moduleIdentifier)
{
    (cast(void) rawContext);
    if (rawDomain is null || moduleIdentifier is null)
    {
        return null;
    }
    try
    {
        Domain domain = cast(Domain) rawDomain;
        string id = fromCString(moduleIdentifier);
        return id.length == 0 ? null : domain.moduleStateValue(id);
    }
    catch (Exception)
    {
        return null;
    }
}

extern(C) private void hostReleaseDomainState(void* rawContext,
    void* rawDomain, const(char)* moduleIdentifier)
{
    (cast(void) rawContext);
    if (rawDomain is null || moduleIdentifier is null)
    {
        return;
    }
    try
    {
        Domain domain = cast(Domain) rawDomain;
        string id = fromCString(moduleIdentifier);
        if (id.length != 0)
        {
            domain.releaseModuleStateValue(id);
        }
    }
    catch (Exception)
    {
    }
}

extern(C) private bluelava_module_status hostRegisterType(void* rawContext,
    const(bluelava_type_descriptor)* descriptor)
{
    if (rawContext is null || descriptor is null)
    {
        return BLUELAVA_MODULE_STATUS_INVALID_ARGUMENT;
    }
    try
    {
        NativeHostBridge bridge = cast(NativeHostBridge) rawContext;
        if (bridge.types is null)
        {
            return BLUELAVA_MODULE_STATUS_UNSUPPORTED_ABI;
        }
        TypeRegistrationStatus status = bridge.types.registerNative(*descriptor);
        return status == TypeRegistrationStatus.success
            ? BLUELAVA_MODULE_STATUS_SUCCESS
            : BLUELAVA_MODULE_STATUS_INVALID_DESCRIPTOR;
    }
    catch (Exception)
    {
        return BLUELAVA_MODULE_STATUS_RUNTIME_FAILURE;
    }
}

extern(C) private bluelava_module_status hostUnregisterType(void* rawContext,
    const(char)* typeIdentifier)
{
    if (rawContext is null || typeIdentifier is null)
    {
        return BLUELAVA_MODULE_STATUS_INVALID_ARGUMENT;
    }
    try
    {
        NativeHostBridge bridge = cast(NativeHostBridge) rawContext;
        if (bridge.types is null)
        {
            return BLUELAVA_MODULE_STATUS_UNSUPPORTED_ABI;
        }
        string id = fromCString(typeIdentifier);
        if (id.length == 0)
        {
            return BLUELAVA_MODULE_STATUS_INVALID_ARGUMENT;
        }
        return bridge.types.unregister(id) == TypeRegistrationStatus.success
            ? BLUELAVA_MODULE_STATUS_SUCCESS
            : BLUELAVA_MODULE_STATUS_RUNTIME_FAILURE;
    }
    catch (Exception)
    {
        return BLUELAVA_MODULE_STATUS_RUNTIME_FAILURE;
    }
}

extern(C) private bluelava_module_status hostAttachComponent(void* rawContext,
    void* rawDomain, ulong entityId, const(char)* typeIdentifier,
    const(void)* initialData, size_t dataSize)
{
    (cast(void) rawContext);
    if (rawDomain is null || entityId == 0 || typeIdentifier is null)
    {
        return BLUELAVA_MODULE_STATUS_INVALID_ARGUMENT;
    }
    try
    {
        Domain domain = cast(Domain) rawDomain;
        string id = fromCString(typeIdentifier);
        const(ubyte)[] bytes = (initialData !is null && dataSize > 0)
            ? (cast(const(ubyte)*) initialData)[0 .. dataSize] : null;
        return domain.components().attachRaw(entityId, id, bytes) == ComponentStatus.success
            ? BLUELAVA_MODULE_STATUS_SUCCESS
            : BLUELAVA_MODULE_STATUS_RUNTIME_FAILURE;
    }
    catch (Exception)
    {
        return BLUELAVA_MODULE_STATUS_RUNTIME_FAILURE;
    }
}

extern(C) private void* hostGetComponent(void* rawContext,
    void* rawDomain, ulong entityId, const(char)* typeIdentifier)
{
    (cast(void) rawContext);
    if (rawDomain is null || entityId == 0 || typeIdentifier is null)
    {
        return null;
    }
    try
    {
        Domain domain = cast(Domain) rawDomain;
        string id = fromCString(typeIdentifier);
        return id.length == 0 ? null : domain.components().getRaw(entityId, id);
    }
    catch (Exception)
    {
        return null;
    }
}

extern(C) private bluelava_module_status hostRemoveComponent(void* rawContext,
    void* rawDomain, ulong entityId, const(char)* typeIdentifier)
{
    (cast(void) rawContext);
    if (rawDomain is null || entityId == 0 || typeIdentifier is null)
    {
        return BLUELAVA_MODULE_STATUS_INVALID_ARGUMENT;
    }
    try
    {
        Domain domain = cast(Domain) rawDomain;
        string id = fromCString(typeIdentifier);
        return domain.components().remove(entityId, id) == ComponentStatus.success
            ? BLUELAVA_MODULE_STATUS_SUCCESS
            : BLUELAVA_MODULE_STATUS_RUNTIME_FAILURE;
    }
    catch (Exception)
    {
        return BLUELAVA_MODULE_STATUS_RUNTIME_FAILURE;
    }
}

final class NativeModuleAdapter : EngineModule, ModuleLifecycle, DomainModule
{
    private NativeLibrary library;
    private NativeHostBridge hostBridge;
    private bluelava_module_host nativeHost;
    private bluelava_module_instance* nativeInstance;
    private bool destroyed;
    private bool unloadOnDestroy;

    private this(NativeLibrary owningLibrary, ModuleRegistry modules,
        TypeRegistry types, bool unloadWhenDestroyed)
    {
        library = owningLibrary;
        unloadOnDestroy = unloadWhenDestroyed;
        hostBridge = new NativeHostBridge(modules, types);
        populateNativeModuleHost(nativeHost, hostBridge);
    }

    static EngineModule create(NativeLibrary owningLibrary, ModuleRegistry modules,
        TypeRegistry types, bool unloadWhenDestroyed = false)
    {
        if (owningLibrary is null || !owningLibrary.isLoaded())
        {
            return null;
        }
        owningLibrary.retain();
        NativeModuleAdapter adapter = new NativeModuleAdapter(
            owningLibrary, modules, types, unloadWhenDestroyed);
        bluelava_module_error nativeError;
        bluelava_module_status status = owningLibrary.nativeEntry.lifecycle.create(
            &adapter.nativeHost, &adapter.nativeInstance, &nativeError);
        if (status != BLUELAVA_MODULE_STATUS_SUCCESS || adapter.nativeInstance is null)
        {
            string ignored;
            owningLibrary.release(ignored);
            return null;
        }
        return adapter;
    }

    bool initializeModule()
    {
        if (destroyed || nativeInstance is null)
        {
            return false;
        }
        bluelava_module_error err;
        return library.nativeEntry.lifecycle.initialize(nativeInstance, &err) ==
            BLUELAVA_MODULE_STATUS_SUCCESS;
    }

    bool startModule()
    {
        if (destroyed || nativeInstance is null)
        {
            return false;
        }
        bluelava_module_error err;
        return library.nativeEntry.lifecycle.start(nativeInstance, &err) ==
            BLUELAVA_MODULE_STATUS_SUCCESS;
    }

    bool executeModule(ulong deltaNanoseconds)
    {
        if (destroyed || nativeInstance is null)
        {
            return false;
        }
        bluelava_module_error err;
        return library.nativeEntry.lifecycle.execute(nativeInstance,
            deltaNanoseconds, &err) == BLUELAVA_MODULE_STATUS_SUCCESS;
    }

    void shutdownModule()
    {
        if (!destroyed && nativeInstance !is null)
        {
            library.nativeEntry.lifecycle.shutdown(nativeInstance);
        }
    }

    void destroyModule()
    {
        if (destroyed)
        {
            return;
        }
        destroyed = true;
        if (nativeInstance !is null)
        {
            library.nativeEntry.lifecycle.destroy(nativeInstance);
            nativeInstance = null;
        }
        if (library !is null)
        {
            string ignored;
            library.release(ignored);
            if (unloadOnDestroy && library.referenceCount == 0)
            {
                library.release(ignored);
            }
            library = null;
        }
    }

    bool initializeDomain(void* domain)
    {
        auto dom = library.nativeEntry.domain_lifecycle;
        if (dom is null || dom.initialize is null)
        {
            return true;
        }
        bluelava_module_error err;
        return dom.initialize(nativeInstance, domain, &err) == BLUELAVA_MODULE_STATUS_SUCCESS;
    }

    bool startDomain(void* domain)
    {
        auto dom = library.nativeEntry.domain_lifecycle;
        if (dom is null || dom.start is null)
        {
            return true;
        }
        bluelava_module_error err;
        return dom.start(nativeInstance, domain, &err) == BLUELAVA_MODULE_STATUS_SUCCESS;
    }

    bool pauseDomain(void* domain)
    {
        auto dom = library.nativeEntry.domain_lifecycle;
        if (dom is null || dom.pause is null)
        {
            return true;
        }
        bluelava_module_error err;
        return dom.pause(nativeInstance, domain, &err) == BLUELAVA_MODULE_STATUS_SUCCESS;
    }

    bool resumeDomain(void* domain)
    {
        auto dom = library.nativeEntry.domain_lifecycle;
        if (dom is null || dom.resume is null)
        {
            return true;
        }
        bluelava_module_error err;
        return dom.resume(nativeInstance, domain, &err) == BLUELAVA_MODULE_STATUS_SUCCESS;
    }

    bool stopDomain(void* domain)
    {
        auto dom = library.nativeEntry.domain_lifecycle;
        if (dom !is null && dom.stop !is null)
        {
            dom.stop(nativeInstance, domain);
        }
        return true;
    }

    void destroyDomain(void* domain)
    {
        auto dom = library.nativeEntry.domain_lifecycle;
        if (dom !is null && dom.destroy !is null)
        {
            dom.destroy(nativeInstance, domain);
        }
    }

    bool fixedUpdateDomain(void* domain, ulong deltaNanoseconds)
    {
        auto dom = library.nativeEntry.domain_lifecycle;
        if (dom is null || dom.fixed_update is null)
        {
            return true;
        }
        bluelava_module_error err;
        return dom.fixed_update(nativeInstance, domain, deltaNanoseconds, &err) ==
            BLUELAVA_MODULE_STATUS_SUCCESS;
    }

    bool variableUpdateDomain(void* domain, ulong deltaNanoseconds)
    {
        auto dom = library.nativeEntry.domain_lifecycle;
        if (dom is null || dom.variable_update is null)
        {
            return true;
        }
        bluelava_module_error err;
        return dom.variable_update(nativeInstance, domain, deltaNanoseconds, &err) ==
            BLUELAVA_MODULE_STATUS_SUCCESS;
    }
}
