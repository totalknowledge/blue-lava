// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.scripting_resource;

import bluelava.core.resource_cache : ResourceCache, ResourceHandle;
import bluelava.core.scripting;
import bluelava.sulfur.native;
import std.conv : to;

/// Resource surface of the script API. Reads go through the engine's `ResourceCache`, so
/// scripts share its counting, budgets and invalidation. Pass `functions()` to
/// `ScriptRuntime.create` as additional functions; the object must outlive that runtime.
final class ScriptResourceApi
{
    private ResourceCache cache;
    private string[] grantedResources;
    private sulfur_execution_policy* policy;

    this(ResourceCache resourceCache, const string[] resources = null)
    {
        cache = resourceCache;
        grantedResources = resources.dup;
    }

    package void setPolicy(sulfur_execution_policy* policy)
    {
        this.policy = policy;
    }

    ScriptFunction[] functions()
    {
        void* self = cast(void*) this;
        return [
            ScriptFunction(ScriptApiSurface.resource, "resource_bytes",
                new ScriptSignature([SULFUR_EMBED_STRING], SULFUR_EMBED_BYTES),
                &scriptCallTrampoline!(ScriptResourceApi, "resourceBytes", "resource_bytes"), self),
            ScriptFunction(ScriptApiSurface.resource, "resource_version",
                new ScriptSignature([SULFUR_EMBED_STRING], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptResourceApi, "resourceVersion", "resource_version"), self),
        ];
    }

    private bool acquire(ref ScriptCall call, out ResourceHandle handle)
    {
        string identifier;
        if (!call.expectArguments(1) || !call.text(0, identifier))
        {
            return false;
        }
        size_t identity;
        foreach (index, allowed; grantedResources)
        {
            if (allowed == identifier)
            {
                identity = index + 1;
                break;
            }
        }
        if (identity == 0 || !sulfur_execution_policy_allows(policy, SULFUR_EXECUTION_RESOURCE,
            null, identity))
        {
            call.fail(SULFUR_EMBED_ERROR_POLICY, "resource '" ~ identifier ~ "' is not granted");
            return false;
        }
        if (cache is null)
        {
            call.failRuntime("resource cache unavailable");
            return false;
        }
        sulfur_status status = cache.acquireBytes(identifier, handle);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            call.failRuntime("cannot load resource " ~ identifier ~ ": " ~ to!string(status));
            return false;
        }
        return true;
    }

    /// resource_bytes(identifier): an owned copy of the stored resource bytes.
    sulfur_status resourceBytes(ref ScriptCall call)
    {
        ResourceHandle handle;
        if (!acquire(call, handle))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        scope (exit) handle.release();
        const(ubyte)[] bytes = handle.bytes();
        sulfur_embed_value borrowed;
        borrowed.kind = SULFUR_EMBED_BYTES;
        borrowed.as.bytes.data = bytes.ptr;
        borrowed.as.bytes.size = bytes.length;
        if (call.result is null)
        {
            return SULFUR_STATUS_SUCCESS;
        }
        *call.result = sulfur_embed_value.init;
        return sulfur_embed_value_retain(&borrowed, call.result);
    }

    /// resource_version(identifier): increases each time the cache reloads the resource.
    sulfur_status resourceVersion(ref ScriptCall call)
    {
        ResourceHandle handle;
        if (!acquire(call, handle))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        scope (exit) handle.release();
        return call.returnInteger(cast(long) handle.resourceVersion());
    }
}
