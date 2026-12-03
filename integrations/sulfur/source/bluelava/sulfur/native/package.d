// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.sulfur.native;

extern(C):

alias sulfurStatus = int;
enum sulfurStatusSuccess = 0;
enum sulfurStatusInvalidArgument = 1;
enum sulfurStatusInvalidDeviceIndex = 2;
enum sulfurStatusNoVulkanImplementation = 3;
enum sulfurStatusUnsupportedVulkanVersion = 4;
enum sulfurStatusNoPhysicalDevices = 5;
enum sulfurStatusEnumerationFailed = 6;
enum sulfurStatusInitializationFailed = 7;
enum sulfurStatusAllocationFailed = 8;
enum sulfurStatusUnsupported = 9;
enum sulfurStatusResourceBusy = 10;
enum sulfurStatusInvalidRange = 11;
enum sulfurStatusDeviceLost = 12;
enum sulfurStatusTransferFailed = 13;
enum sulfurStatusInvalidProgram = 14;
enum sulfurStatusComputeFailed = 15;

struct sulfurEventContext;
struct sulfurEventLoop;
struct sulfurRuntime;

alias sulfurEventSubscription = ulong;
alias sulfurEventSource = ulong;
alias sulfurEventTimer = ulong;
alias sulfurEventEndpoint = ulong;
alias sulfurEventConnection = ulong;
alias sulfurRuntimePhase = ulong;
alias sulfurRuntimeHook = ulong;

alias sulfurEventCopyFn = sulfurStatus function(void*, const(void)*, void*);
alias sulfurEventDestroyFn = void function(void*, void*);
alias sulfurEventHandlerFn = sulfurEventFlow function(const(void)*, void*);
alias sulfurEventClockFn = ulong function(void*);
alias sulfurRuntimeHookFn = sulfurStatus function(sulfurRuntime*, const(sulfurRuntimeContext)*, void*);

enum sulfurEventFlow
{
    sulfurEventContinue,
    sulfurEventStop,
}

struct sulfurEventType
{
    size_t size;
    sulfurEventCopyFn copy;
    sulfurEventDestroyFn destroy;
    void* user;
    size_t function(const(void)*, void*) retainedSize;
}

struct sulfurEventConfig
{
    size_t queueCapacity;
    size_t dispatchLimit;
    size_t endpointLimit;
    size_t connectionLimit;
    size_t connectedPayloadBytes;
    size_t cascadeLimit;
    bool oncePerTimestamp;
    bool orderedConnected;
}

enum sulfurRuntimeMode
{
    sulfurRuntimeContinuous,
    sulfurRuntimeFixedRate,
    sulfurRuntimeEventDriven,
    sulfurRuntimeManual,
}

enum sulfurRuntimeState
{
    sulfurRuntimeCreated,
    sulfurRuntimeInitializing,
    sulfurRuntimeRunning,
    sulfurRuntimeStopping,
    sulfurRuntimeCleaningUp,
    sulfurRuntimeStopped,
}

struct sulfurRuntimeContext
{
    ulong deltaNs;
    ulong elapsedNs;
    ulong fixedDeltaNs;
    ulong simulationTimeNs;
    ulong tick;
    ulong frame;
    double interpolation;
    sulfurRuntimePhase phase;
}

alias sulfurRuntimePaceFn = sulfurStatus function(void*);

struct sulfurRuntimeConfig
{
    sulfurRuntimeMode mode;
    ulong fixedDeltaNs;
    ulong tickIntervalNs;
    ulong frameIntervalNs;
    ulong maxElapsedNs;
    uint maxFixedUpdates;
    bool renderOnDemand;
    sulfurEventClockFn clock;
    void* clockUser;
    sulfurRuntimePaceFn externalPace;
    void* paceUser;
}

enum sulfurRuntimePhaseInitialize = 1UL;
enum sulfurRuntimePhaseStartup = 2UL;
enum sulfurRuntimePhaseBeginTick = 3UL;
enum sulfurRuntimePhasePoll = 4UL;
enum sulfurRuntimePhaseDispatch = 5UL;
enum sulfurRuntimePhaseFixedUpdate = 6UL;
enum sulfurRuntimePhaseUpdate = 7UL;
enum sulfurRuntimePhasePrepare = 8UL;
enum sulfurRuntimePhaseRender = 9UL;
enum sulfurRuntimePhasePresent = 10UL;
enum sulfurRuntimePhaseEndTick = 11UL;
enum sulfurRuntimePhaseShutdown = 12UL;
enum sulfurRuntimePhaseCleanup = 13UL;

const(char)* sulfur_status_string(sulfurStatus status);

sulfurStatus sulfur_event_context_create(const(sulfurEventConfig)* config, sulfurEventContext** context);
void sulfur_event_context_destroy(sulfurEventContext* context);
sulfurStatus sulfur_event_on(sulfurEventContext* context, const(sulfurEventType)* type,
    int priority, sulfurEventHandlerFn handler, void* user,
    sulfurEventSubscription* subscription);
sulfurStatus sulfur_event_emit(sulfurEventContext* context, const(sulfurEventType)* type,
    const(void)* payload);
sulfurStatus sulfur_event_enqueue(sulfurEventContext* context, const(sulfurEventType)* type,
    const(void)* payload);
sulfurStatus sulfur_event_dispatch(sulfurEventContext* context, size_t limit,
    size_t* dispatched);
sulfurStatus sulfur_event_off(sulfurEventContext* context,
    sulfurEventSubscription subscription);

sulfurStatus sulfur_runtime_create(const(sulfurRuntimeConfig)* config, sulfurRuntime** runtime);
void sulfur_runtime_destroy(sulfurRuntime* runtime);
sulfurStatus sulfur_runtime_get_events(sulfurRuntime* runtime, sulfurEventContext** events);
sulfurStatus sulfur_runtime_hook_add(sulfurRuntime* runtime, sulfurRuntimePhase phase,
    int priority, sulfurRuntimeHookFn callback, void* user,
    sulfurRuntimeHook* hook);
sulfurStatus sulfur_runtime_hook_remove(sulfurRuntime* runtime,
    sulfurRuntimeHook hook);
sulfurStatus sulfur_runtime_initialize(sulfurRuntime* runtime);
sulfurStatus sulfur_runtime_tick(sulfurRuntime* runtime);
sulfurStatus sulfur_runtime_run(sulfurRuntime* runtime);
sulfurStatus sulfur_runtime_request_stop(sulfurRuntime* runtime);
sulfurStatus sulfur_runtime_shutdown(sulfurRuntime* runtime);
sulfurStatus sulfur_runtime_request_render(sulfurRuntime* runtime);
sulfurRuntimeState sulfur_runtime_get_state(const(sulfurRuntime)* runtime);

unittest
{
    assert(sulfur_status_string(sulfurStatusSuccess) !is null);

    sulfurEventContext* events;
    assert(sulfur_event_context_create(null, &events) == sulfurStatusSuccess);

    static struct TestPayload
    {
        ulong value;
    }

    static TestPayload payload = {42};
    static sulfurEventType eventType = sulfurEventType(TestPayload.sizeof, null, null, null, null);
    static ulong eventCount;

    extern(C) static sulfurEventFlow receiveEvent(const(void)* rawPayload, void* user)
    {
        assert(user is null);
        const(TestPayload)* testPayload = cast(const(TestPayload)*) rawPayload;
        assert(testPayload.value == 42);
        ++eventCount;
        return sulfurEventFlow.sulfurEventContinue;
    }

    sulfurEventSubscription subscription;
    assert(sulfur_event_on(events, &eventType, 0, &receiveEvent, null, &subscription) == sulfurStatusSuccess);
    assert(sulfur_event_emit(events, &eventType, &payload) == sulfurStatusSuccess);
    assert(eventCount == 1);
    sulfur_event_context_destroy(events);

    sulfurRuntimeConfig config;
    config = sulfurRuntimeConfig.init;
    config.mode = sulfurRuntimeMode.sulfurRuntimeManual;
    config.renderOnDemand = true;

    sulfurRuntime* runtime;
    assert(sulfur_runtime_create(&config, &runtime) == sulfurStatusSuccess);
    assert(sulfur_runtime_initialize(runtime) == sulfurStatusSuccess);

    static ulong hookCount;
    extern(C) static sulfurStatus receiveHook(sulfurRuntime* nativeRuntime,
        const(sulfurRuntimeContext)* context, void* user)
    {
        assert(nativeRuntime !is null);
        assert(context !is null);
        assert(user is null);
        ++hookCount;
        return sulfurStatusSuccess;
    }

    sulfurRuntimeHook hook;
    assert(sulfur_runtime_hook_add(runtime, sulfurRuntimePhaseUpdate, 0,
        &receiveHook, null, &hook) == sulfurStatusSuccess);
    assert(sulfur_runtime_tick(runtime) == sulfurStatusSuccess);
    assert(hookCount == 1);
    assert(sulfur_runtime_shutdown(runtime) == sulfurStatusSuccess);
    sulfur_runtime_destroy(runtime);
}
