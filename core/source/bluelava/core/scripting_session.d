// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.scripting_session;

import bluelava.core.context : EngineContext;
import bluelava.core.persistence_model : PersistenceRecordMetadata, PersistenceScopeDefinition;
import bluelava.core.scripting;
import bluelava.core.session;
import bluelava.sulfur.native;
import std.conv : to;

/// Authorized game session API surface exposed to gameplay/menu scripts when
/// `scripting.api.session` is granted. Every operation delegates authorization,
/// scope permissions, and execution authority enforcement to Core's `GameSessionManager`
/// and `PersistenceManager`.
final class ScriptSessionApi
{
    private EngineContext engine;
    private ulong owningDomain;

    this(EngineContext owningContext, ulong domain = 0)
    {
        engine = owningContext;
        owningDomain = domain;
    }

    ScriptFunction[] functions()
    {
        void* self = cast(void*) this;
        auto noArgsI64 = new ScriptSignature(null, SULFUR_EMBED_I64);
        auto noArgsStr = new ScriptSignature(null, SULFUR_EMBED_STRING);
        auto strToI64 = new ScriptSignature([SULFUR_EMBED_STRING], SULFUR_EMBED_I64);
        auto i64ToI64 = new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_I64);
        auto str2ToI64 = new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_STRING], SULFUR_EMBED_I64);
        auto strI64ToI64 = new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_I64], SULFUR_EMBED_I64);
        auto str3ToI64 = new ScriptSignature(
            [SULFUR_EMBED_STRING, SULFUR_EMBED_STRING, SULFUR_EMBED_STRING], SULFUR_EMBED_I64);
        auto str2I64ToStr = new ScriptSignature(
            [SULFUR_EMBED_STRING, SULFUR_EMBED_STRING, SULFUR_EMBED_I64], SULFUR_EMBED_STRING);

        return [
            ScriptFunction(ScriptApiSurface.session, "session_state", noArgsStr,
                &scriptCallTrampoline!(ScriptSessionApi, "stateName", "session_state"), self),
            ScriptFunction(ScriptApiSurface.session, "session_generation", noArgsI64,
                &scriptCallTrampoline!(ScriptSessionApi, "sessionGeneration", "session_generation"), self),
            ScriptFunction(ScriptApiSurface.session, "session_active_save", noArgsStr,
                &scriptCallTrampoline!(ScriptSessionApi, "activeSave", "session_active_save"), self),
            ScriptFunction(ScriptApiSurface.session, "session_active_scope", noArgsStr,
                &scriptCallTrampoline!(ScriptSessionApi, "activeScope", "session_active_scope"), self),
            ScriptFunction(ScriptApiSurface.session, "session_has_authority", noArgsI64,
                &scriptCallTrampoline!(ScriptSessionApi, "hasAuthority", "session_has_authority"), self),
            ScriptFunction(ScriptApiSurface.session, "session_start_new_game", noArgsI64,
                &scriptCallTrampoline!(ScriptSessionApi, "startNewGame", "session_start_new_game"), self),
            ScriptFunction(ScriptApiSurface.session, "session_enable_domain", strI64ToI64,
                &scriptCallTrampoline!(ScriptSessionApi, "enableDomain", "session_enable_domain"), self),
            ScriptFunction(ScriptApiSurface.session, "session_continue_game", strToI64,
                &scriptCallTrampoline!(ScriptSessionApi, "continueGame", "session_continue_game"), self),
            ScriptFunction(ScriptApiSurface.session, "session_save_count", str2ToI64,
                &scriptCallTrampoline!(ScriptSessionApi, "saveCount", "session_save_count"), self),
            ScriptFunction(ScriptApiSurface.session, "session_save_at", str2I64ToStr,
                &scriptCallTrampoline!(ScriptSessionApi, "saveAt", "session_save_at"), self),
            ScriptFunction(ScriptApiSurface.session, "session_save_game", str3ToI64,
                &scriptCallTrampoline!(ScriptSessionApi, "saveGame", "session_save_game"), self),
            ScriptFunction(ScriptApiSurface.session, "session_load_game", str2ToI64,
                &scriptCallTrampoline!(ScriptSessionApi, "loadGame", "session_load_game"), self),
            ScriptFunction(ScriptApiSurface.session, "session_pause", noArgsI64,
                &scriptCallTrampoline!(ScriptSessionApi, "pause", "session_pause"), self),
            ScriptFunction(ScriptApiSurface.session, "session_resume", noArgsI64,
                &scriptCallTrampoline!(ScriptSessionApi, "resume", "session_resume"), self),
            ScriptFunction(ScriptApiSurface.session, "session_end", i64ToI64,
                &scriptCallTrampoline!(ScriptSessionApi, "endSession", "session_end"), self),
            ScriptFunction(ScriptApiSurface.session, "session_return_to_menu", i64ToI64,
                &scriptCallTrampoline!(ScriptSessionApi, "returnToMenu", "session_return_to_menu"), self),
            ScriptFunction(ScriptApiSurface.session, "session_exit", i64ToI64,
                &scriptCallTrampoline!(ScriptSessionApi, "exitApplication", "session_exit"), self),
        ];
    }

    private GameSessionManager manager(ref ScriptCall call)
    {
        if (engine is null || engine.isDestroyed() || engine.session() is null)
        {
            call.failRuntime("session manager unavailable");
            return null;
        }
        return engine.session();
    }

    private bool requireControlAllowed(GameSessionManager sm, ref ScriptCall call)
    {
        if (!sm.scriptSessionControlAllowed())
        {
            call.fail(SULFUR_EMBED_ERROR_POLICY, "script session control is disabled by game configuration");
            return false;
        }
        return true;
    }

    private bool requireScopePermission(GameSessionManager sm, string scopeId,
        bool needRead, bool needSave, bool needRestore, ref ScriptCall call)
    {
        string targetScope = scopeId.length != 0 ? scopeId : sm.resolveDefaultSaveScope();
        if (targetScope.length == 0)
            return true; // Let GameSessionManager report notConfigured.
        PersistenceScopeDefinition def;
        if (!engine.persistence().lookupScope(targetScope, def))
            return true; // Let PersistenceManager report scopeNotFound.
        if (needRead && !def.allowScriptRead && !def.allowScriptSave && !def.allowScriptRestore)
        {
            call.fail(SULFUR_EMBED_ERROR_POLICY,
                "script is not authorized to list saves for scope '" ~ targetScope ~ "'");
            return false;
        }
        if (needSave && !def.allowScriptSave)
        {
            call.fail(SULFUR_EMBED_ERROR_POLICY,
                "script is not authorized to save scope '" ~ targetScope ~ "'");
            return false;
        }
        if (needRestore && !def.allowScriptRestore)
        {
            call.fail(SULFUR_EMBED_ERROR_POLICY,
                "script is not authorized to restore scope '" ~ targetScope ~ "'");
            return false;
        }
        return true;
    }

    private static sulfur_status returnStringValue(ref ScriptCall call, string value)
    {
        if (call.result is null)
            return SULFUR_STATUS_SUCCESS;
        sulfur_embed_value borrowed;
        borrowed.kind = SULFUR_EMBED_STRING;
        borrowed.as.string.data = value.length == 0 ? "".ptr : value.ptr;
        borrowed.as.string.size = value.length;
        *call.result = sulfur_embed_value.init;
        return sulfur_embed_value_retain(&borrowed, call.result);
    }

    private static sulfur_status failSessionStatus(ref ScriptCall call, SessionStatus status, string error)
    {
        if (status == SessionStatus.authorityViolation || status == SessionStatus.unauthorized)
        {
            return call.fail(SULFUR_EMBED_ERROR_POLICY,
                error.length == 0 ? status.to!string : error);
        }
        return call.failRuntime(error.length == 0 ? status.to!string : error);
    }

    sulfur_status stateName(ref ScriptCall call)
    {
        if (!call.expectArguments(0)) return SULFUR_STATUS_INVALID_ARGUMENT;
        auto sm = manager(call);
        if (sm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        return returnStringValue(call, sm.state().to!string);
    }

    sulfur_status sessionGeneration(ref ScriptCall call)
    {
        if (!call.expectArguments(0)) return SULFUR_STATUS_INVALID_ARGUMENT;
        auto sm = manager(call);
        if (sm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(cast(long) sm.sessionGeneration());
    }

    sulfur_status activeSave(ref ScriptCall call)
    {
        if (!call.expectArguments(0)) return SULFUR_STATUS_INVALID_ARGUMENT;
        auto sm = manager(call);
        if (sm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        return returnStringValue(call, sm.activeSaveIdentifier());
    }

    sulfur_status activeScope(ref ScriptCall call)
    {
        if (!call.expectArguments(0)) return SULFUR_STATUS_INVALID_ARGUMENT;
        auto sm = manager(call);
        if (sm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        return returnStringValue(call, sm.activeScope());
    }

    sulfur_status hasAuthority(ref ScriptCall call)
    {
        if (!call.expectArguments(0)) return SULFUR_STATUS_INVALID_ARGUMENT;
        auto sm = manager(call);
        if (sm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(sm.hasAuthority() ? 1 : 0);
    }

    sulfur_status startNewGame(ref ScriptCall call)
    {
        if (!call.expectArguments(0)) return SULFUR_STATUS_INVALID_ARGUMENT;
        auto sm = manager(call);
        if (sm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        if (!requireControlAllowed(sm, call)) return SULFUR_STATUS_INVALID_ARGUMENT;
        SessionResult res = sm.startNewGameFromScript(owningDomain);
        if (!res.ok()) return failSessionStatus(call, res.status, res.error);
        return call.returnInteger(1);
    }

    sulfur_status enableDomain(ref ScriptCall call)
    {
        string identifier;
        long enabled;
        if (!call.expectArguments(2) || !call.text(0, identifier) || !call.integer(1, enabled))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto sm = manager(call);
        if (sm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        if (!requireControlAllowed(sm, call)) return SULFUR_STATUS_INVALID_ARGUMENT;
        SessionStatus st = sm.setGameplayDomainEnabled(identifier, enabled != 0);
        if (st != SessionStatus.success)
            return failSessionStatus(call, st, "'" ~ identifier ~ "' is not a gameplay domain");
        return call.returnInteger(1);
    }

    sulfur_status continueGame(ref ScriptCall call)
    {
        string scopeId;
        if (!call.expectArguments(1) || !call.text(0, scopeId))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto sm = manager(call);
        if (sm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        if (!requireControlAllowed(sm, call)) return SULFUR_STATUS_INVALID_ARGUMENT;
        if (!requireScopePermission(sm, scopeId, false, false, true, call))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        SessionLoadOptions opts;
        opts.scopeIdentifier = scopeId;
        SessionResult res = sm.continueLatestGame(opts);
        if (!res.ok()) return failSessionStatus(call, res.status, res.error);
        return call.returnInteger(1);
    }

    sulfur_status saveCount(ref ScriptCall call)
    {
        string scopeId, category;
        if (!call.expectArguments(2) || !call.text(0, scopeId) || !call.text(1, category))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto sm = manager(call);
        if (sm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        if (!requireScopePermission(sm, scopeId, true, false, false, call))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        PersistenceRecordMetadata[] saves;
        string err;
        SessionStatus st = sm.listSavedGames(scopeId, saves, err, "", category);
        if (st != SessionStatus.success) return failSessionStatus(call, st, err);
        return call.returnInteger(cast(long) saves.length);
    }

    sulfur_status saveAt(ref ScriptCall call)
    {
        string scopeId, category;
        long index;
        if (!call.expectArguments(3) || !call.text(0, scopeId) ||
            !call.text(1, category) || !call.integer(2, index))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto sm = manager(call);
        if (sm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        if (!requireScopePermission(sm, scopeId, true, false, false, call))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        PersistenceRecordMetadata[] saves;
        string err;
        SessionStatus st = sm.listSavedGames(scopeId, saves, err, "", category);
        if (st != SessionStatus.success) return failSessionStatus(call, st, err);
        if (index < 0 || cast(size_t) index >= saves.length)
            return call.failRuntime("save index out of range");
        return returnStringValue(call, saves[cast(size_t) index].saveIdentifier);
    }

    sulfur_status saveGame(ref ScriptCall call)
    {
        string scopeId, saveId, displayName;
        if (!call.expectArguments(3) || !call.text(0, scopeId) ||
            !call.text(1, saveId) || !call.text(2, displayName))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto sm = manager(call);
        if (sm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        if (!requireControlAllowed(sm, call)) return SULFUR_STATUS_INVALID_ARGUMENT;
        if (!requireScopePermission(sm, scopeId, false, true, false, call))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        SessionSaveOptions opts;
        opts.scopeIdentifier = scopeId;
        opts.displayName = displayName;
        SessionResult res = sm.saveGame(saveId, opts);
        if (!res.ok()) return failSessionStatus(call, res.status, res.error);
        return call.returnInteger(1);
    }

    sulfur_status loadGame(ref ScriptCall call)
    {
        string scopeId, saveId;
        if (!call.expectArguments(2) || !call.text(0, scopeId) || !call.text(1, saveId))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto sm = manager(call);
        if (sm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        if (!requireControlAllowed(sm, call)) return SULFUR_STATUS_INVALID_ARGUMENT;
        if (!requireScopePermission(sm, scopeId, false, false, true, call))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        SessionLoadOptions opts;
        opts.scopeIdentifier = scopeId;
        SessionResult res = sm.loadGame(saveId, opts);
        if (!res.ok()) return failSessionStatus(call, res.status, res.error);
        return call.returnInteger(1);
    }

    sulfur_status pause(ref ScriptCall call)
    {
        if (!call.expectArguments(0)) return SULFUR_STATUS_INVALID_ARGUMENT;
        auto sm = manager(call);
        if (sm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        if (!requireControlAllowed(sm, call)) return SULFUR_STATUS_INVALID_ARGUMENT;
        SessionResult res = sm.pauseGameplay();
        if (!res.ok()) return failSessionStatus(call, res.status, res.error);
        return call.returnInteger(1);
    }

    sulfur_status resume(ref ScriptCall call)
    {
        if (!call.expectArguments(0)) return SULFUR_STATUS_INVALID_ARGUMENT;
        auto sm = manager(call);
        if (sm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        if (!requireControlAllowed(sm, call)) return SULFUR_STATUS_INVALID_ARGUMENT;
        SessionResult res = sm.resumeGameplay();
        if (!res.ok()) return failSessionStatus(call, res.status, res.error);
        return call.returnInteger(1);
    }

    sulfur_status endSession(ref ScriptCall call)
    {
        long saveFlag;
        if (!call.expectArguments(1) || !call.integer(0, saveFlag))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto sm = manager(call);
        if (sm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        if (!requireControlAllowed(sm, call)) return SULFUR_STATUS_INVALID_ARGUMENT;
        if (saveFlag != 0 && !requireScopePermission(sm, "", false, true, false, call))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        SessionEndOptions opts;
        opts.saveBeforeEnd = (saveFlag != 0);
        SessionResult res = sm.endSession(opts);
        if (!res.ok()) return failSessionStatus(call, res.status, res.error);
        return call.returnInteger(1);
    }

    sulfur_status returnToMenu(ref ScriptCall call)
    {
        long saveFlag;
        if (!call.expectArguments(1) || !call.integer(0, saveFlag))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto sm = manager(call);
        if (sm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        if (!requireControlAllowed(sm, call)) return SULFUR_STATUS_INVALID_ARGUMENT;
        if (saveFlag != 0 && !requireScopePermission(sm, "", false, true, false, call))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        SessionEndOptions opts;
        opts.saveBeforeEnd = (saveFlag != 0);
        SessionResult res = sm.returnToMainMenu(opts);
        if (!res.ok()) return failSessionStatus(call, res.status, res.error);
        return call.returnInteger(1);
    }

    sulfur_status exitApplication(ref ScriptCall call)
    {
        long saveFlag;
        if (!call.expectArguments(1) || !call.integer(0, saveFlag))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto sm = manager(call);
        if (sm is null) return SULFUR_STATUS_INVALID_ARGUMENT;
        if (!requireControlAllowed(sm, call)) return SULFUR_STATUS_INVALID_ARGUMENT;
        if (saveFlag != 0 && !requireScopePermission(sm, "", false, true, false, call))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        SessionExitOptions opts;
        opts.saveBeforeExit = (saveFlag != 0);
        SessionResult res = sm.requestExit(opts);
        if (!res.ok()) return failSessionStatus(call, res.status, res.error);
        return call.returnInteger(1);
    }
}

/// Returns the `session_lifecycle` script event descriptor for session transition callbacks.
ScriptEvent[] sessionScriptEvents()
{
    return [
        ScriptEvent(ScriptApiSurface.session, "session_lifecycle",
            &sessionLifecycleEventType, &convertSessionLifecycleEvent),
    ];
}

private extern(C) sulfur_status convertSessionLifecycleEvent(const(void)* payload, void*,
    sulfur_embed_value* argument) nothrow
{
    if (payload is null || argument is null)
        return SULFUR_STATUS_INVALID_ARGUMENT;
    import bluelava.core.scripting_runtime : scriptEventIntegers;
    auto event = cast(const(SessionLifecycleEvent)*) payload;
    string[5] keys = ["transition", "previous_state", "current_state", "status", "generation"];
    ulong[5] values = [
        cast(ulong) event.transition,
        cast(ulong) event.previousState,
        cast(ulong) event.currentState,
        cast(ulong) event.status,
        event.sessionGeneration,
    ];
    return scriptEventIntegers(keys[], values[], argument);
}
