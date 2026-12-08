// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.scripting_packages;

import bluelava.core.content_package;
import bluelava.core.context : EngineContext;
import bluelava.core.manifest : ContentPackageKind, ManifestStatus;
import bluelava.core.scripting;
import bluelava.sulfur.native;
import std.array : split;
import std.conv : to;

/// Library-neutral content package API surface exposed to gameplay scripts when
/// `scripting.api.packages` is granted. Exposes discovery, compatibility/authorization
/// queries, activation/deactivation requests, activation ordering, and preference
/// persistence without ever exposing raw Wardrobe database handles.
final class ScriptPackageApi
{
    private EngineContext engine;

    this(EngineContext owningContext)
    {
        engine = owningContext;
    }

    ScriptFunction[] functions()
    {
        void* self = cast(void*) this;
        auto noArgsI64 = new ScriptSignature(null, SULFUR_EMBED_I64);
        auto i64ToStr = new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_STRING);
        auto strToStr = new ScriptSignature([SULFUR_EMBED_STRING], SULFUR_EMBED_STRING);
        auto strToI64 = new ScriptSignature([SULFUR_EMBED_STRING], SULFUR_EMBED_I64);

        return [
            ScriptFunction(ScriptApiSurface.packages, "package_count", noArgsI64,
                &scriptCallTrampoline!(ScriptPackageApi, "packageCount", "package_count"), self),
            ScriptFunction(ScriptApiSurface.packages, "package_at", i64ToStr,
                &scriptCallTrampoline!(ScriptPackageApi, "packageAt", "package_at"), self),
            ScriptFunction(ScriptApiSurface.packages, "package_kind", strToStr,
                &scriptCallTrampoline!(ScriptPackageApi, "packageKind", "package_kind"), self),
            ScriptFunction(ScriptApiSurface.packages, "package_version", strToStr,
                &scriptCallTrampoline!(ScriptPackageApi, "packageVersion", "package_version"), self),
            ScriptFunction(ScriptApiSurface.packages, "package_state", strToStr,
                &scriptCallTrampoline!(ScriptPackageApi, "packageState", "package_state"), self),
            ScriptFunction(ScriptApiSurface.packages, "package_is_active", strToI64,
                &scriptCallTrampoline!(ScriptPackageApi, "packageIsActive", "package_is_active"), self),
            ScriptFunction(ScriptApiSurface.packages, "package_is_verified", strToI64,
                &scriptCallTrampoline!(ScriptPackageApi, "packageIsVerified", "package_is_verified"), self),
            ScriptFunction(ScriptApiSurface.packages, "package_active_count", noArgsI64,
                &scriptCallTrampoline!(ScriptPackageApi, "activeCount", "package_active_count"), self),
            ScriptFunction(ScriptApiSurface.packages, "package_active_at", i64ToStr,
                &scriptCallTrampoline!(ScriptPackageApi, "activeAt", "package_active_at"), self),
            ScriptFunction(ScriptApiSurface.packages, "package_request_activate", strToI64,
                &scriptCallTrampoline!(ScriptPackageApi, "requestActivate", "package_request_activate"), self),
            ScriptFunction(ScriptApiSurface.packages, "package_request_deactivate", strToI64,
                &scriptCallTrampoline!(ScriptPackageApi, "requestDeactivate", "package_request_deactivate"), self),
            ScriptFunction(ScriptApiSurface.packages, "package_set_order", strToI64,
                &scriptCallTrampoline!(ScriptPackageApi, "setOrder", "package_set_order"), self),
            ScriptFunction(ScriptApiSurface.packages, "package_save_preferences", noArgsI64,
                &scriptCallTrampoline!(ScriptPackageApi, "savePreferences", "package_save_preferences"), self),
        ];
    }

    private ContentPackageManager manager(ref ScriptCall call)
    {
        if (engine is null || engine.isDestroyed() || engine.packages() is null)
        {
            call.failRuntime("content package manager unavailable");
            return null;
        }
        return engine.packages();
    }

    private static sulfur_status returnStringValue(ref ScriptCall call, string value)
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

    sulfur_status packageCount(ref ScriptCall call)
    {
        auto mgr = manager(call);
        if (mgr is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(cast(long) mgr.discoveredPackages().length);
    }

    sulfur_status packageAt(ref ScriptCall call)
    {
        auto mgr = manager(call);
        if (mgr is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        long idx;
        if (!call.integer(0, idx)) return SULFUR_STATUS_INVALID_ARGUMENT;
        auto list = mgr.discoveredPackages();
        if (idx < 0 || cast(size_t) idx >= list.length)
            return returnStringValue(call, "");
        return returnStringValue(call, list[cast(size_t) idx].manifest.identifier);
    }

    sulfur_status packageKind(ref ScriptCall call)
    {
        auto mgr = manager(call);
        if (mgr is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        string id;
        if (!call.text(0, id)) return SULFUR_STATUS_INVALID_ARGUMENT;
        ContentPackageRecord rec;
        if (!mgr.lookupPackage(id, rec)) return returnStringValue(call, "");
        return returnStringValue(call, rec.manifest.packageKind.to!string);
    }

    sulfur_status packageVersion(ref ScriptCall call)
    {
        auto mgr = manager(call);
        if (mgr is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        string id;
        if (!call.text(0, id)) return SULFUR_STATUS_INVALID_ARGUMENT;
        ContentPackageRecord rec;
        if (!mgr.lookupPackage(id, rec)) return returnStringValue(call, "");
        return returnStringValue(call, formatModuleVersion(rec.manifest.gameVersion));
    }

    sulfur_status packageState(ref ScriptCall call)
    {
        auto mgr = manager(call);
        if (mgr is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        string id;
        if (!call.text(0, id)) return SULFUR_STATUS_INVALID_ARGUMENT;
        ContentPackageRecord rec;
        if (!mgr.lookupPackage(id, rec)) return returnStringValue(call, "");
        return returnStringValue(call, rec.state.to!string);
    }

    sulfur_status packageIsActive(ref ScriptCall call)
    {
        auto mgr = manager(call);
        if (mgr is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        string id;
        if (!call.text(0, id)) return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(mgr.isPackageActive(id) ? 1 : 0);
    }

    sulfur_status packageIsVerified(ref ScriptCall call)
    {
        auto mgr = manager(call);
        if (mgr is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        string id;
        if (!call.text(0, id)) return SULFUR_STATUS_INVALID_ARGUMENT;
        ContentPackageRecord rec;
        if (!mgr.lookupPackage(id, rec)) return call.returnInteger(0);
        return call.returnInteger(rec.integrityVerified ? 1 : 0);
    }

    sulfur_status activeCount(ref ScriptCall call)
    {
        auto mgr = manager(call);
        if (mgr is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(cast(long) mgr.activePackageOrder().length);
    }

    sulfur_status activeAt(ref ScriptCall call)
    {
        auto mgr = manager(call);
        if (mgr is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        long idx;
        if (!call.integer(0, idx)) return SULFUR_STATUS_INVALID_ARGUMENT;
        auto order = mgr.activePackageOrder();
        if (idx < 0 || cast(size_t) idx >= order.length)
            return returnStringValue(call, "");
        return returnStringValue(call, order[cast(size_t) idx]);
    }

    /// Returns 1 if activated immediately, 2 if saved and restart is required, 0 on failure.
    sulfur_status requestActivate(ref ScriptCall call)
    {
        auto mgr = manager(call);
        if (mgr is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        string id;
        if (!call.text(0, id)) return SULFUR_STATUS_INVALID_ARGUMENT;
        string err;
        bool restart;
        if (!mgr.requestActivate(id, null, err, restart))
            return call.returnInteger(0);
        return call.returnInteger(restart ? 2 : 1);
    }

    /// Returns 1 if deactivated immediately, 2 if saved and restart is required, 0 on failure.
    sulfur_status requestDeactivate(ref ScriptCall call)
    {
        auto mgr = manager(call);
        if (mgr is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        string id;
        if (!call.text(0, id)) return SULFUR_STATUS_INVALID_ARGUMENT;
        string err;
        bool restart;
        if (!mgr.requestDeactivate(id, err, restart))
            return call.returnInteger(0);
        return call.returnInteger(restart ? 2 : 1);
    }

    sulfur_status setOrder(ref ScriptCall call)
    {
        auto mgr = manager(call);
        if (mgr is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        string csv;
        if (!call.text(0, csv)) return SULFUR_STATUS_INVALID_ARGUMENT;
        string[] items;
        foreach (p; csv.split(","))
            if (p.length != 0) items ~= p;
        string err;
        return call.returnInteger(mgr.setActivationOrder(items, err) ? 1 : 0);
    }

    sulfur_status savePreferences(ref ScriptCall call)
    {
        auto mgr = manager(call);
        if (mgr is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        if (mgr.savePreferencesToConfiguration() != ManifestStatus.success) return call.returnInteger(0);
        string error;
        if (!engine.configuration().saveUserPreferences(error)) return call.failRuntime(error);
        return call.returnInteger(1);
    }
}

/// Returns the `package_lifecycle` script event descriptor for package discovery and activation callbacks.
ScriptEvent[] packageScriptEvents()
{
    return [
        ScriptEvent(ScriptApiSurface.packages, "package_lifecycle",
            &packageLifecycleEventType, &convertPackageLifecycleEvent),
    ];
}

private extern(C) sulfur_status convertPackageLifecycleEvent(const(void)* payload, void*,
    sulfur_embed_value* argument) nothrow
{
    if (payload is null || argument is null)
        return SULFUR_STATUS_INVALID_ARGUMENT;
    import bluelava.core.scripting_runtime : scriptEventIntegers;
    auto ev = cast(const(PackageLifecycleEvent)*) payload;
    string[3] keys = ["kind", "state", "requiresRestart"];
    ulong[3] values = [
        cast(ulong) ev.kind,
        cast(ulong) ev.state,
        ev.requiresRestart ? 1UL : 0UL,
    ];
    return scriptEventIntegers(keys[], values[], argument);
}
