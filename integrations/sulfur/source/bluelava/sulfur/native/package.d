// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.sulfur.native;

public import sulfur_bindings;

/// A borrowed Audio context remains valid until its release callback is called on the owner thread.
interface SulfurAudioContextAccess
{
    sulfur_status acquireAudioContext(out sulfur_audio_context* audio, out void delegate() release);
}

/// Exposes a borrowed Sulfur audio renderer and gain bus so media capabilities (e.g. Video)
/// route audio through the existing Audio capability's master and group volume controls.
interface SulfurAudioRouteAccess
{
    sulfur_status acquireAudioRoute(string domain, string group,
        out sulfur_audio_renderer* renderer, out sulfur_audio_gain_bus* bus, out void delegate() release);
}

interface SulfurUiTextureAccess
{
    sulfur_status setControlTexture(ulong identifier, sulfur_graphics_texture* texture,
        uint sourceWidth, uint sourceHeight, double width, double height);
}

unittest
{
    assert(sulfur_status_string(SULFUR_STATUS_SUCCESS) !is null);

    sulfur_event_context* events;
    assert(sulfur_event_context_create(null, &events) == SULFUR_STATUS_SUCCESS);

    static struct TestPayload
    {
        ulong value;
    }

    static TestPayload payload = {42};
    static sulfur_event_type eventType = sulfur_event_type(TestPayload.sizeof, null, null, null, null);
    static ulong eventCount;

    extern(C) static sulfur_event_flow receiveEvent(const(void)* rawPayload, void* user)
    {
        assert(user is null);
        const(TestPayload)* testPayload = cast(const(TestPayload)*) rawPayload;
        assert(testPayload.value == 42);
        ++eventCount;
        return sulfur_event_flow.SULFUR_EVENT_CONTINUE;
    }

    sulfur_event_subscription subscription;
    assert(sulfur_event_on(events, &eventType, 0, &receiveEvent, null, &subscription) == SULFUR_STATUS_SUCCESS);
    assert(sulfur_event_emit(events, &eventType, &payload) == SULFUR_STATUS_SUCCESS);
    assert(eventCount == 1);
    sulfur_event_context_destroy(events);

    sulfur_runtime_configuration config;
    config.mode = sulfur_runtime_mode.SULFUR_RUNTIME_MANUAL;
    config.render_on_demand = true;

    sulfur_runtime* runtime;
    assert(sulfur_runtime_create(&config, &runtime) == SULFUR_STATUS_SUCCESS);
    assert(sulfur_runtime_initialize(runtime) == SULFUR_STATUS_SUCCESS);

    static ulong hookCount;
    extern(C) static sulfur_status receiveHook(sulfur_runtime* nativeRuntime,
        const(sulfur_runtime_context)* context, void* user)
    {
        assert(nativeRuntime !is null);
        assert(context !is null);
        assert(user is null);
        ++hookCount;
        return SULFUR_STATUS_SUCCESS;
    }

    sulfur_runtime_hook hook;
    assert(sulfur_runtime_hook_add(runtime, SULFUR_RUNTIME_UPDATE, 0,
        &receiveHook, null, &hook) == SULFUR_STATUS_SUCCESS);
    assert(sulfur_runtime_tick(runtime) == SULFUR_STATUS_SUCCESS);
    assert(hookCount == 1);
    assert(sulfur_runtime_shutdown(runtime) == SULFUR_STATUS_SUCCESS);
    sulfur_runtime_destroy(runtime);

    char[64] media;
    sulfur_asset_resource decoded;
    assert(sulfur_asset_data_uri_decode("data:application/octet-stream;base64,AQIDBA==\0".ptr,
        16, media.ptr, &decoded) == SULFUR_STATUS_SUCCESS);
    assert(decoded.size == 4);
    sulfur_asset_resource_release(&decoded);
    assert(decoded.data is null);

    static ulong[16] scheduledValues;
    extern(C) static void fillRange(void* user, ulong first, ulong end, uint worker)
    {
        assert(user is null);
        assert(worker < SULFUR_SCHEDULER_NATIVE_MAX_WORKERS);
        foreach (index; first .. end)
        {
            scheduledValues[cast(size_t) index] = index + 1;
        }
    }

    uint workers = sulfur_scheduler_run_native(scheduledValues.length, 4.0, &fillRange, null);
    assert(workers >= 1);
    foreach (index, item; scheduledValues)
    {
        assert(item == index + 1);
    }
}
