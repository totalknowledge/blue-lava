// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.scripting_persistence;

import bluelava.core.context : EngineContext;
import bluelava.core.persistence;
import bluelava.core.scripting;
import bluelava.core.types : PropertyValue, PropertyValueKind;
import bluelava.sulfur.native;
import std.conv : to;

/// Authorized persistence API surface exposed to gameplay scripts when `scripting.api.persistence`
/// is granted. Every operation delegates authorization and authority enforcement to Core's
/// `PersistenceManager`, independent of the requesting script.
final class ScriptPersistenceApi
{
    private EngineContext engine;
    private string scriptId;

    this(EngineContext owningContext, string scriptIdentifier = "")
    {
        engine = owningContext;
        scriptId = scriptIdentifier;
    }

    ScriptFunction[] functions()
    {
        void* self = cast(void*) this;
        auto noArgsI64 = new ScriptSignature(null, SULFUR_EMBED_I64);
        auto i64ToStr = new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_STRING);
        auto str2ToI64 = new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_STRING], SULFUR_EMBED_I64);
        auto str2ToF64 = new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_STRING], SULFUR_EMBED_F64);
        auto str2ToStr = new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_STRING], SULFUR_EMBED_STRING);
        auto str2I64ToI64 = new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_STRING, SULFUR_EMBED_I64], SULFUR_EMBED_I64);
        auto str2F64ToI64 = new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_STRING, SULFUR_EMBED_F64], SULFUR_EMBED_I64);
        auto str3ToI64 = new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_STRING, SULFUR_EMBED_STRING], SULFUR_EMBED_I64);
        auto str2I64ToStr = new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_STRING, SULFUR_EMBED_I64], SULFUR_EMBED_STRING);
        auto strToI64 = new ScriptSignature([SULFUR_EMBED_STRING], SULFUR_EMBED_I64);

        return [
            ScriptFunction(ScriptApiSurface.persistence, "persistence_scope_count", noArgsI64,
                &scriptCallTrampoline!(ScriptPersistenceApi, "scopeCount", "persistence_scope_count"), self),
            ScriptFunction(ScriptApiSurface.persistence, "persistence_scope_at", i64ToStr,
                &scriptCallTrampoline!(ScriptPersistenceApi, "scopeAt", "persistence_scope_at"), self),
            ScriptFunction(ScriptApiSurface.persistence, "persistence_has", str2ToI64,
                &scriptCallTrampoline!(ScriptPersistenceApi, "hasKey", "persistence_has"), self),
            ScriptFunction(ScriptApiSurface.persistence, "persistence_get_integer", str2ToI64,
                &scriptCallTrampoline!(ScriptPersistenceApi, "getInteger", "persistence_get_integer"), self),
            ScriptFunction(ScriptApiSurface.persistence, "persistence_get_number", str2ToF64,
                &scriptCallTrampoline!(ScriptPersistenceApi, "getNumber", "persistence_get_number"), self),
            ScriptFunction(ScriptApiSurface.persistence, "persistence_get_text", str2ToStr,
                &scriptCallTrampoline!(ScriptPersistenceApi, "getText", "persistence_get_text"), self),
            ScriptFunction(ScriptApiSurface.persistence, "persistence_set_integer", str2I64ToI64,
                &scriptCallTrampoline!(ScriptPersistenceApi, "setInteger", "persistence_set_integer"), self),
            ScriptFunction(ScriptApiSurface.persistence, "persistence_set_number", str2F64ToI64,
                &scriptCallTrampoline!(ScriptPersistenceApi, "setNumber", "persistence_set_number"), self),
            ScriptFunction(ScriptApiSurface.persistence, "persistence_set_text", str3ToI64,
                &scriptCallTrampoline!(ScriptPersistenceApi, "setText", "persistence_set_text"), self),
            ScriptFunction(ScriptApiSurface.persistence, "persistence_delete", str2ToI64,
                &scriptCallTrampoline!(ScriptPersistenceApi, "deleteKey", "persistence_delete"), self),
            ScriptFunction(ScriptApiSurface.persistence, "persistence_script_get_integer", str2ToI64,
                &scriptCallTrampoline!(ScriptPersistenceApi, "scriptGetInteger", "persistence_script_get_integer"), self),
            ScriptFunction(ScriptApiSurface.persistence, "persistence_script_set_integer", str2I64ToI64,
                &scriptCallTrampoline!(ScriptPersistenceApi, "scriptSetInteger", "persistence_script_set_integer"), self),
            ScriptFunction(ScriptApiSurface.persistence, "persistence_script_get_text", str2ToStr,
                &scriptCallTrampoline!(ScriptPersistenceApi, "scriptGetText", "persistence_script_get_text"), self),
            ScriptFunction(ScriptApiSurface.persistence, "persistence_script_set_text", str3ToI64,
                &scriptCallTrampoline!(ScriptPersistenceApi, "scriptSetText", "persistence_script_set_text"), self),
            ScriptFunction(ScriptApiSurface.persistence, "persistence_save", str3ToI64,
                &scriptCallTrampoline!(ScriptPersistenceApi, "save", "persistence_save"), self),
            ScriptFunction(ScriptApiSurface.persistence, "persistence_checkpoint", str2ToI64,
                &scriptCallTrampoline!(ScriptPersistenceApi, "checkpoint", "persistence_checkpoint"), self),
            ScriptFunction(ScriptApiSurface.persistence, "persistence_restore", str2ToI64,
                &scriptCallTrampoline!(ScriptPersistenceApi, "restore", "persistence_restore"), self),
            ScriptFunction(ScriptApiSurface.persistence, "persistence_save_count", str2ToI64,
                &scriptCallTrampoline!(ScriptPersistenceApi, "saveCount", "persistence_save_count"), self),
            ScriptFunction(ScriptApiSurface.persistence, "persistence_save_at", str2I64ToStr,
                &scriptCallTrampoline!(ScriptPersistenceApi, "saveAt", "persistence_save_at"), self),
            ScriptFunction(ScriptApiSurface.persistence, "persistence_delete_save", str2ToI64,
                &scriptCallTrampoline!(ScriptPersistenceApi, "deleteSave", "persistence_delete_save"), self),
            ScriptFunction(ScriptApiSurface.persistence, "persistence_status", strToI64,
                &scriptCallTrampoline!(ScriptPersistenceApi, "status", "persistence_status"), self),
            ScriptFunction(ScriptApiSurface.persistence, "persistence_pending_count", noArgsI64,
                &scriptCallTrampoline!(ScriptPersistenceApi, "pendingCount", "persistence_pending_count"), self),
        ];
    }

    private PersistenceManager manager(ref ScriptCall call)
    {
        if (engine is null || engine.isDestroyed() || engine.persistence() is null)
        {
            call.failRuntime("persistence manager unavailable");
            return null;
        }
        return engine.persistence();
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

    private static sulfur_status failPersistenceStatus(ref ScriptCall call,
        PersistenceStatus status, string error)
    {
        if (status == PersistenceStatus.unauthorized ||
            status == PersistenceStatus.authorityViolation ||
            status == PersistenceStatus.destinationViolation)
        {
            return call.fail(SULFUR_EMBED_ERROR_POLICY,
                error.length == 0 ? status.to!string : error);
        }
        return call.failRuntime(error.length == 0 ? status.to!string : error);
    }

    private string scopedScriptKey(string key) const
    {
        string prefix = scriptId.length == 0 ? "default" : scriptId;
        return "script." ~ prefix ~ "." ~ key;
    }

    sulfur_status scopeCount(ref ScriptCall call)
    {
        if (!call.expectArguments(0)) return SULFUR_STATUS_INVALID_ARGUMENT;
        auto pm = manager(call);
        if (pm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(cast(long) pm.scriptAuthorizedScopes().length);
    }

    sulfur_status scopeAt(ref ScriptCall call)
    {
        long index;
        if (!call.expectArguments(1) || !call.integer(0, index)) return SULFUR_STATUS_INVALID_ARGUMENT;
        auto pm = manager(call);
        if (pm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        string[] list = pm.scriptAuthorizedScopes();
        if (index < 0 || cast(size_t) index >= list.length)
        {
            return call.failRuntime("scope index out of range");
        }
        return returnStringValue(call, list[cast(size_t) index]);
    }

    sulfur_status hasKey(ref ScriptCall call)
    {
        string scopeId, key;
        if (!call.expectArguments(2) || !call.text(0, scopeId) || !call.text(1, key))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto pm = manager(call);
        if (pm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        PropertyValue val;
        string err;
        PersistenceStatus st = pm.scriptGetData(scopeId, key, val, err);
        if (st == PersistenceStatus.success) return call.returnInteger(1);
        if (st == PersistenceStatus.notFound) return call.returnInteger(0);
        return failPersistenceStatus(call, st, err);
    }

    sulfur_status getInteger(ref ScriptCall call)
    {
        string scopeId, key;
        if (!call.expectArguments(2) || !call.text(0, scopeId) || !call.text(1, key))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto pm = manager(call);
        if (pm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        PropertyValue val;
        string err;
        PersistenceStatus st = pm.scriptGetData(scopeId, key, val, err);
        if (st != PersistenceStatus.success) return failPersistenceStatus(call, st, err);
        if (val.kind == PropertyValueKind.signedInteger || val.kind == PropertyValueKind.enumeration)
            return call.returnInteger(val.signedValue);
        if (val.kind == PropertyValueKind.unsignedInteger)
            return call.returnInteger(cast(long) val.unsignedValue);
        if (val.kind == PropertyValueKind.boolean)
            return call.returnInteger(val.booleanValue ? 1 : 0);
        return call.failRuntime("persisted value is not an integer");
    }

    sulfur_status getNumber(ref ScriptCall call)
    {
        string scopeId, key;
        if (!call.expectArguments(2) || !call.text(0, scopeId) || !call.text(1, key))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto pm = manager(call);
        if (pm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        PropertyValue val;
        string err;
        PersistenceStatus st = pm.scriptGetData(scopeId, key, val, err);
        if (st != PersistenceStatus.success) return failPersistenceStatus(call, st, err);
        if (val.kind == PropertyValueKind.floatingPoint)
            return call.returnFloat(val.floatingValue);
        if (val.kind == PropertyValueKind.signedInteger)
            return call.returnFloat(cast(double) val.signedValue);
        if (val.kind == PropertyValueKind.unsignedInteger)
            return call.returnFloat(cast(double) val.unsignedValue);
        return call.failRuntime("persisted value is not a number");
    }

    sulfur_status getText(ref ScriptCall call)
    {
        string scopeId, key;
        if (!call.expectArguments(2) || !call.text(0, scopeId) || !call.text(1, key))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto pm = manager(call);
        if (pm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        PropertyValue val;
        string err;
        PersistenceStatus st = pm.scriptGetData(scopeId, key, val, err);
        if (st != PersistenceStatus.success) return failPersistenceStatus(call, st, err);
        if (val.kind != PropertyValueKind.string)
            return call.failRuntime("persisted value is not a string");
        return returnStringValue(call, val.stringValue);
    }

    sulfur_status setInteger(ref ScriptCall call)
    {
        string scopeId, key;
        long value;
        if (!call.expectArguments(3) || !call.text(0, scopeId) || !call.text(1, key) || !call.integer(2, value))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto pm = manager(call);
        if (pm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        string err;
        PersistenceStatus st = pm.scriptSetData(scopeId, key, propInt(value), err);
        if (st != PersistenceStatus.success) return failPersistenceStatus(call, st, err);
        return call.returnInteger(1);
    }

    sulfur_status setNumber(ref ScriptCall call)
    {
        string scopeId, key;
        double value;
        if (!call.expectArguments(3) || !call.text(0, scopeId) || !call.text(1, key) || !call.floating(2, value))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto pm = manager(call);
        if (pm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        string err;
        PersistenceStatus st = pm.scriptSetData(scopeId, key, propFloat(value), err);
        if (st != PersistenceStatus.success) return failPersistenceStatus(call, st, err);
        return call.returnInteger(1);
    }

    sulfur_status setText(ref ScriptCall call)
    {
        string scopeId, key, value;
        if (!call.expectArguments(3) || !call.text(0, scopeId) || !call.text(1, key) || !call.text(2, value))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto pm = manager(call);
        if (pm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        string err;
        PersistenceStatus st = pm.scriptSetData(scopeId, key, propString(value), err);
        if (st != PersistenceStatus.success) return failPersistenceStatus(call, st, err);
        return call.returnInteger(1);
    }

    sulfur_status deleteKey(ref ScriptCall call)
    {
        string scopeId, key;
        if (!call.expectArguments(2) || !call.text(0, scopeId) || !call.text(1, key))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto pm = manager(call);
        if (pm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        string err;
        PersistenceStatus st = pm.scriptDeleteData(scopeId, key, err);
        if (st == PersistenceStatus.notFound) return call.returnInteger(0);
        if (st != PersistenceStatus.success) return failPersistenceStatus(call, st, err);
        return call.returnInteger(1);
    }

    sulfur_status scriptGetInteger(ref ScriptCall call)
    {
        string scopeId, key;
        if (!call.expectArguments(2) || !call.text(0, scopeId) || !call.text(1, key))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto pm = manager(call);
        if (pm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        PropertyValue val;
        string err;
        PersistenceStatus st = pm.scriptGetData(scopeId, scopedScriptKey(key), val, err);
        if (st != PersistenceStatus.success) return failPersistenceStatus(call, st, err);
        if (val.kind == PropertyValueKind.signedInteger) return call.returnInteger(val.signedValue);
        if (val.kind == PropertyValueKind.unsignedInteger) return call.returnInteger(cast(long) val.unsignedValue);
        return call.failRuntime("persisted script value is not an integer");
    }

    sulfur_status scriptSetInteger(ref ScriptCall call)
    {
        string scopeId, key;
        long value;
        if (!call.expectArguments(3) || !call.text(0, scopeId) || !call.text(1, key) || !call.integer(2, value))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto pm = manager(call);
        if (pm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        string err;
        PersistenceStatus st = pm.scriptSetData(scopeId, scopedScriptKey(key), propInt(value), err);
        if (st != PersistenceStatus.success) return failPersistenceStatus(call, st, err);
        return call.returnInteger(1);
    }

    sulfur_status scriptGetText(ref ScriptCall call)
    {
        string scopeId, key;
        if (!call.expectArguments(2) || !call.text(0, scopeId) || !call.text(1, key))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto pm = manager(call);
        if (pm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        PropertyValue val;
        string err;
        PersistenceStatus st = pm.scriptGetData(scopeId, scopedScriptKey(key), val, err);
        if (st != PersistenceStatus.success) return failPersistenceStatus(call, st, err);
        if (val.kind != PropertyValueKind.string) return call.failRuntime("persisted script value is not a string");
        return returnStringValue(call, val.stringValue);
    }

    sulfur_status scriptSetText(ref ScriptCall call)
    {
        string scopeId, key, value;
        if (!call.expectArguments(3) || !call.text(0, scopeId) || !call.text(1, key) || !call.text(2, value))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto pm = manager(call);
        if (pm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        string err;
        PersistenceStatus st = pm.scriptSetData(scopeId, scopedScriptKey(key), propString(value), err);
        if (st != PersistenceStatus.success) return failPersistenceStatus(call, st, err);
        return call.returnInteger(1);
    }

    sulfur_status save(ref ScriptCall call)
    {
        string scopeId, saveId, category;
        if (!call.expectArguments(3) || !call.text(0, scopeId) ||
            !call.text(1, saveId) || !call.text(2, category))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto pm = manager(call);
        if (pm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        PersistenceResult res = pm.scriptSave(scopeId, saveId, category);
        if (!res.ok()) return failPersistenceStatus(call, res.status, res.error);
        return call.returnInteger(cast(long) res.sequenceNumber);
    }

    sulfur_status checkpoint(ref ScriptCall call)
    {
        string scopeId, saveId;
        if (!call.expectArguments(2) || !call.text(0, scopeId) || !call.text(1, saveId))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto pm = manager(call);
        if (pm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        PersistenceResult res = pm.scriptSave(scopeId, saveId, "checkpoint");
        if (!res.ok()) return failPersistenceStatus(call, res.status, res.error);
        return call.returnInteger(cast(long) res.sequenceNumber);
    }

    sulfur_status restore(ref ScriptCall call)
    {
        string scopeId, saveId;
        if (!call.expectArguments(2) || !call.text(0, scopeId) || !call.text(1, saveId))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto pm = manager(call);
        if (pm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        PersistenceResult res = pm.scriptRestore(scopeId, saveId);
        if (!res.ok()) return failPersistenceStatus(call, res.status, res.error);
        return call.returnInteger(1);
    }

    sulfur_status saveCount(ref ScriptCall call)
    {
        string scopeId, category;
        if (!call.expectArguments(2) || !call.text(0, scopeId) || !call.text(1, category))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto pm = manager(call);
        if (pm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        PersistenceScopeDefinition scopeDef;
        if (!pm.lookupScope(scopeId, scopeDef))
            return failPersistenceStatus(call, PersistenceStatus.scopeNotFound, "unknown scope");
        if (!scopeDef.allowScriptRead && !scopeDef.allowScriptSave && !scopeDef.allowScriptRestore)
            return failPersistenceStatus(call, PersistenceStatus.unauthorized, "scope listing not permitted");
        PersistenceRecordMetadata[] saves;
        string err;
        PersistenceStatus st = pm.listSaves(scopeId, saves, err, "", category);
        if (st != PersistenceStatus.success) return failPersistenceStatus(call, st, err);
        return call.returnInteger(cast(long) saves.length);
    }

    sulfur_status saveAt(ref ScriptCall call)
    {
        string scopeId, category;
        long index;
        if (!call.expectArguments(3) || !call.text(0, scopeId) ||
            !call.text(1, category) || !call.integer(2, index))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto pm = manager(call);
        if (pm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        PersistenceScopeDefinition scopeDef;
        if (!pm.lookupScope(scopeId, scopeDef))
            return failPersistenceStatus(call, PersistenceStatus.scopeNotFound, "unknown scope");
        if (!scopeDef.allowScriptRead && !scopeDef.allowScriptSave && !scopeDef.allowScriptRestore)
            return failPersistenceStatus(call, PersistenceStatus.unauthorized, "scope listing not permitted");
        PersistenceRecordMetadata[] saves;
        string err;
        PersistenceStatus st = pm.listSaves(scopeId, saves, err, "", category);
        if (st != PersistenceStatus.success) return failPersistenceStatus(call, st, err);
        if (index < 0 || cast(size_t) index >= saves.length)
            return call.failRuntime("save index out of range");
        return returnStringValue(call, saves[cast(size_t) index].saveIdentifier);
    }

    sulfur_status deleteSave(ref ScriptCall call)
    {
        string scopeId, saveId;
        if (!call.expectArguments(2) || !call.text(0, scopeId) || !call.text(1, saveId))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto pm = manager(call);
        if (pm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        PersistenceScopeDefinition scopeDef;
        if (!pm.lookupScope(scopeId, scopeDef))
            return failPersistenceStatus(call, PersistenceStatus.scopeNotFound, "unknown scope");
        if (!scopeDef.allowScriptSave)
            return failPersistenceStatus(call, PersistenceStatus.unauthorized, "script cannot delete saves in scope");
        string err;
        PersistenceStatus st = pm.deleteSave(scopeId, saveId, err);
        if (st != PersistenceStatus.success) return failPersistenceStatus(call, st, err);
        return call.returnInteger(1);
    }

    sulfur_status status(ref ScriptCall call)
    {
        string scopeId;
        if (!call.expectArguments(1) || !call.text(0, scopeId))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto pm = manager(call);
        if (pm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(cast(long) pm.lastStatus(scopeId));
    }

    sulfur_status pendingCount(ref ScriptCall call)
    {
        if (!call.expectArguments(0)) return SULFUR_STATUS_INVALID_ARGUMENT;
        auto pm = manager(call);
        if (pm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(cast(long) pm.pendingAsyncOperations());
    }
}

/// Returns the `persistence_lifecycle` script event descriptor for completion and failure callbacks.
ScriptEvent[] persistenceScriptEvents()
{
    return [
        ScriptEvent(ScriptApiSurface.persistence, "persistence_lifecycle",
            &persistenceLifecycleEventType, &convertPersistenceLifecycleEvent),
    ];
}

private extern(C) sulfur_status convertPersistenceLifecycleEvent(const(void)* payload, void*,
    sulfur_embed_value* argument) nothrow
{
    if (payload is null || argument is null)
        return SULFUR_STATUS_INVALID_ARGUMENT;
    import bluelava.core.scripting_runtime : scriptEventIntegers;
    auto event = cast(const(PersistenceLifecycleEvent)*) payload;
    string[3] keys = ["kind", "status", "sequence"];
    ulong[3] values = [
        cast(ulong) event.kind,
        cast(ulong) event.status,
        event.sequenceNumber,
    ];
    return scriptEventIntegers(keys[], values[], argument);
}
