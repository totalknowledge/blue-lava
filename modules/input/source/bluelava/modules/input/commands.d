// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.input.commands;

import bluelava.core.command : CommandRoute, CommandStatus;
import bluelava.core.context : EngineContext;
import bluelava.core.entity_model : EntityReference;
import bluelava.core.manifest : CommandBindingTarget, CommandBindingTrigger, CommandInputBinding;
import bluelava.core.persistence_model : propArray, propBool, propFloat, propMap;
import bluelava.core.types;
import bluelava.modules.input.api : InputActionPhase, InputActionValueKind;
import bluelava.modules.input.events : InputActionEventPayload, inputActionEventType;
import bluelava.sulfur.native;
import std.stdio : stderr;

/// Counters kept by an `InputCommandBridge`.
struct InputCommandStatistics
{
    /// Commands the route accepted (`queued`, `applied` or `success`).
    size_t submitted;
    /// Commands the route refused at once.
    size_t refused;
    /// Bound actions that needed a controlled entity when the participant controlled none.
    size_t withoutTarget;
}

/// Submits the manifest's command bindings (`GameManifest.commandBindings`) when their input
/// actions change. It listens for `inputActionEventType` through Sulfur Events and submits through a
/// `CommandRoute`, so the same game definitions drive the local authority (`LocalCommandRoute`) or
/// a remote one (`ReplicationClient`, which predicts). It holds no gameplay logic of its own.
/// Owner-thread only; call `close()` before destroying the context.
final class InputCommandBridge
{
    private EngineContext engine;
    private CommandInputBinding[][string] byAction;
    private CommandRoute commandRoute;
    private sulfur_event_subscription subscription;
    private InputCommandStatistics counters;
    private string lastRefusal;

    this(EngineContext context, const CommandInputBinding[] bindings, CommandRoute route)
    {
        engine = context;
        commandRoute = route;
        foreach (ref binding; bindings)
        {
            byAction[binding.action] ~= CommandInputBinding(binding.action.idup, binding.domain.idup,
                binding.command.idup, binding.trigger, binding.target, binding.valueProperty.idup);
        }
    }

    sulfur_status open()
    {
        return engine.registerEvent(&inputActionEventType, 0, &onAction, cast(void*) this, &subscription);
    }

    void close()
    {
        if (subscription != 0 && !engine.isDestroyed())
        {
            cast(void) engine.unregisterEvent(subscription);
        }
        subscription = 0;
    }

    /// Changes where commands go, for example when a session switches authority.
    void setRoute(CommandRoute route)
    {
        commandRoute = route;
    }

    InputCommandStatistics statistics() const
    {
        return counters;
    }

    /// Diagnostic of the most recent refusal.
    string lastDiagnostic() const
    {
        return lastRefusal;
    }

    private void handle(const ref InputActionEventPayload event)
    {
        if (commandRoute is null)
        {
            return;
        }
        CommandInputBinding[]* bindings = event.actionName() in byAction;
        if (bindings is null)
        {
            return;
        }
        foreach (ref binding; *bindings)
        {
            if (!triggered(binding.trigger, event))
            {
                continue;
            }
            EntityReference target;
            if (binding.target == CommandBindingTarget.controlledEntity)
            {
                EntityReference[] controlled = commandRoute.controlledEntities(binding.domain);
                if (controlled.length == 0)
                {
                    ++counters.withoutTarget;
                    continue;
                }
                target = controlled[0];
            }
            PropertyValue payload;
            if (binding.valueProperty.length != 0)
            {
                payload = propMap([PropertyMapEntry(binding.valueProperty, actionValue(event))]);
            }
            string diagnostic;
            CommandStatus status = commandRoute.submitCommand(binding.domain, binding.command, target,
                payload, diagnostic);
            if (status == CommandStatus.queued || status == CommandStatus.applied ||
                status == CommandStatus.success)
            {
                ++counters.submitted;
            }
            else
            {
                ++counters.refused;
                lastRefusal = binding.command ~ ": " ~ diagnostic;
            }
        }
    }

    private static bool triggered(CommandBindingTrigger trigger, const ref InputActionEventPayload event)
    {
        final switch (trigger)
        {
        case CommandBindingTrigger.pressed:
            return event.pressed;
        case CommandBindingTrigger.released:
            return event.released;
        case CommandBindingTrigger.changed:
            return event.phase == InputActionPhase.changed || event.pressed || event.released;
        }
    }

    private static PropertyValue actionValue(const ref InputActionEventPayload event)
    {
        final switch (event.valueKind)
        {
        case InputActionValueKind.digital:
            return propBool(event.active);
        case InputActionValueKind.scalar:
            return propFloat(event.scalar);
        case InputActionValueKind.vector2:
        case InputActionValueKind.relative2:
            return propArray([propFloat(event.x), propFloat(event.y)]);
        }
    }

    private extern(C) static sulfur_event_flow onAction(const(void)* payload, void* user)
    {
        try
        {
            (cast(InputCommandBridge) user).handle(*cast(const(InputActionEventPayload)*) payload);
        }
        catch (Exception error)
        {
            try
            {
                stderr.writeln("bluelava.input: command binding: ", error.msg);
            }
            catch (Exception)
            {
            }
        }
        return SULFUR_EVENT_CONTINUE;
    }
}
