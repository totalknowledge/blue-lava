// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.event_batch;

import bluelava.sulfur.native;

/// A handler registered with `EngineContext.registerBatchedEvent`.
struct EventBatchSubscription
{
    ulong value;
}

private enum size_t defaultDispatchLimit = 64;
private enum size_t initialPayloadBytes = 64 * 1024;

private final class Receiver
{
    ulong identifier;
    int priority;
    sulfur_event_handler_function handler;
    void* user;
    bool active = true;
}

private final class Chain
{
    const(sulfur_event_type)* type;
    Receiver[] receivers;
    sulfur_event_subscription subscription;

    sulfur_event_flow deliver(const(void)* payload)
    {
        foreach (receiver; receivers)
        {
            if (receiver.active && receiver.handler(payload, receiver.user) == SULFUR_EVENT_STOP)
                return SULFUR_EVENT_STOP;
        }
        return SULFUR_EVENT_CONTINUE;
    }
}

private extern(C) sulfur_event_flow deliverSingleEvent(const(void)* payload, void* user)
{
    cast(void) (cast(Chain) user).deliver(payload);
    return SULFUR_EVENT_STOP;
}

/// Pulls the pending events of a Sulfur event context as one contiguous batch and delivers them.
/// Event types with batched handlers are delivered without leaving D; other types are emitted
/// through Sulfur. Events that reach Sulfur's own dispatch or emit run the same handlers through
/// one Sulfur subscription per type.
final class EventBatchDispatcher
{
    private Chain[] chains;
    private ulong nextIdentifier = 1;
    private sulfur_event_batch_entry[] entries;
    private ubyte[] payloads;
    private bool delivering;

    sulfur_status register(sulfur_event_context* events, const(sulfur_event_type)* type, int priority,
        sulfur_event_handler_function handler, void* user, EventBatchSubscription* subscription)
    {
        if (events is null || type is null || handler is null || subscription is null)
            return SULFUR_STATUS_INVALID_ARGUMENT;
        Chain chain = find(type);
        if (chain is null)
        {
            chain = new Chain;
            chain.type = type;
            const status = sulfur_event_on(events, cast(sulfur_event_type*) type, int.max, &deliverSingleEvent,
                cast(void*) chain, &chain.subscription);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
            chains ~= chain;
        }
        auto receiver = new Receiver;
        receiver.identifier = nextIdentifier++;
        receiver.priority = priority;
        receiver.handler = handler;
        receiver.user = user;
        size_t position;
        while (position < chain.receivers.length && chain.receivers[position].priority >= priority)
            ++position;
        chain.receivers = chain.receivers[0 .. position] ~ [receiver] ~ chain.receivers[position .. $];
        *subscription = EventBatchSubscription(receiver.identifier);
        return SULFUR_STATUS_SUCCESS;
    }

    sulfur_status unregister(sulfur_event_context* events, EventBatchSubscription subscription)
    {
        if (events is null)
            return SULFUR_STATUS_INVALID_ARGUMENT;
        foreach (chainIndex, chain; chains)
        {
            foreach (index, receiver; chain.receivers)
            {
                if (receiver.identifier != subscription.value)
                    continue;
                receiver.active = false;
                chain.receivers = chain.receivers[0 .. index] ~ chain.receivers[index + 1 .. $];
                if (chain.receivers.length != 0)
                    return SULFUR_STATUS_SUCCESS;
                chains = chains[0 .. chainIndex] ~ chains[chainIndex + 1 .. $];
                return sulfur_event_off(events, chain.subscription);
            }
        }
        return SULFUR_STATUS_INVALID_ARGUMENT;
    }

    sulfur_status dispatch(sulfur_event_context* events, size_t limit, size_t* dispatched)
    {
        if (delivering)
            return sulfur_event_dispatch(events, limit, dispatched);
        if (dispatched !is null)
            *dispatched = 0;
        size_t remaining, capacity;
        sulfur_status status = sulfur_event_pending(events, &remaining, &capacity);
        if (status != SULFUR_STATUS_SUCCESS || remaining == 0)
            return status;
        const allowed = limit == 0 ? defaultDispatchLimit : limit;
        if (remaining > allowed)
            remaining = allowed;
        if (entries.length == 0)
        {
            entries = new sulfur_event_batch_entry[capacity];
            payloads = new ubyte[initialPayloadBytes];
        }

        delivering = true;
        scope (exit) delivering = false;
        while (remaining != 0)
        {
            const requested = remaining < entries.length ? remaining : entries.length;
            size_t count, bytes;
            sulfur_status result = sulfur_event_drain(events, entries.ptr, requested, payloads.ptr,
                payloads.length, &count, &bytes);
            if (result == SULFUR_STATUS_INVALID_RANGE && bytes > payloads.length)
            {
                payloads = new ubyte[bytes * 2];
                continue;
            }
            if (result == SULFUR_STATUS_UNSUPPORTED)
                result = sulfur_event_dispatch(events, 1, &count);
            else if (result == SULFUR_STATUS_SUCCESS)
                result = deliver(events, entries[0 .. count]);
            if (status == SULFUR_STATUS_SUCCESS)
                status = result;
            if (count == 0)
                break;
            remaining -= count;
            if (dispatched !is null)
                *dispatched += count;
            if (count < requested && bytes > payloads.length / 2)
                payloads = new ubyte[payloads.length * 2];
        }
        return status;
    }

    private sulfur_status deliver(sulfur_event_context* events, sulfur_event_batch_entry[] batch)
    {
        scope (exit) sulfur_event_drain_release(batch.ptr, batch.length);
        sulfur_status status = SULFUR_STATUS_SUCCESS;
        foreach (ref entry; batch)
        {
            Chain chain = find(entry.type);
            if (chain !is null)
            {
                cast(void) chain.deliver(entry.payload);
                continue;
            }
            const result = sulfur_event_emit(events, entry.type, entry.payload);
            if (status == SULFUR_STATUS_SUCCESS)
                status = result;
        }
        return status;
    }

    private Chain find(const(sulfur_event_type)* type)
    {
        foreach (chain; chains)
        {
            if (chain.type is type)
                return chain;
        }
        return null;
    }
}
