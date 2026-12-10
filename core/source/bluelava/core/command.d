// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.command;

import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain;
import bluelava.core.domain_types : DomainLifecycleState;
import bluelava.core.entity_model;
import bluelava.core.participant;
import bluelava.core.types;
import bluelava.sulfur.native;
import std.stdio : stderr;

/// Which entity, if any, a command acts on and the relationship the submitter needs to it.
enum CommandTarget : uint
{
    /// The command names no entity.
    none = 0,
    /// The submitter must be able to control the target entity (`EntityControl.canControl`).
    controlledEntity = 1,
    /// The submitter must own the target entity.
    ownedEntity = 2,
}

/// A registered command. `payloadType` names a registered type whose writable properties form the
/// payload schema; an empty `payloadType` takes no payload. `requiredPermission`, when set, is
/// checked with `ParticipantRegistry.permits` in addition to domain membership.
struct CommandDescriptor
{
    string identifier;
    string payloadType;
    string requiredPermission;
    CommandTarget target = CommandTarget.none;
}

enum CommandStatus : uint
{
    success = 0,
    /// Validated and queued; the result follows when the command is applied.
    queued,
    /// The handler applied the command.
    applied,
    /// The handler refused the command.
    rejected,
    unknownCommand,
    invalidArgument,
    participantNotJoined,
    notMember,
    notPermitted,
    notControlled,
    entityNotFound,
    invalidPayload,
    domainNotFound,
    queueFull,
    duplicateCommand,
    contextDestroyed,
}

/// What a handler sees when its command is applied. `payload` points to an instance of the
/// command's payload type, valid only during the call.
struct CommandExecution
{
    EngineContext engine;
    Domain domain;
    ParticipantId participant;
    EntityReference target;
    string command;
    ulong ticket;
    ulong clientSequence;
    const(void)* payload;
    /// True when a replica runs the handler ahead of the authority (`CommandProcessor.predict`);
    /// `participant` is then unset and the authority's result replaces the prediction.
    bool predicted;
}

/// A handler's decision: `applied` or `rejected`, with a diagnostic for rejections.
struct CommandResult
{
    CommandStatus status = CommandStatus.applied;
    string diagnostic;
}

alias CommandHandler = CommandResult delegate(ref CommandExecution execution);

/// Final result of a submitted command.
struct CommandOutcome
{
    ulong ticket;
    ParticipantId participant;
    string command;
    ulong clientSequence;
    CommandStatus status;
    string diagnostic;
}

/// Sulfur event payload emitted when a queued command is applied or refused.
/// `CommandProcessor.outcome` has the diagnostic.
struct CommandResultEvent
{
    ulong contextIdentifier;
    ulong participant;
    ulong ticket;
    ulong clientSequence;
    CommandStatus status;
}

/// Sulfur event type for command results.
static immutable sulfur_event_type commandResultEventType = sulfur_event_type(
    CommandResultEvent.sizeof, null, null, null, null);

/// Commands a participant may have queued at once.
enum size_t defaultCommandQueueLimit = 256;

/// Outcomes kept for `CommandProcessor.outcome`.
enum size_t commandOutcomeHistory = 1024;

private struct RegisteredCommand
{
    CommandDescriptor descriptor;
    CommandHandler handler;
}

private struct QueuedCommand
{
    ulong ticket;
    ParticipantId participant;
    string domainIdentifier;
    string command;
    EntityReference target;
    ulong clientSequence;
    void* payload;
}

/// Where one participant's gameplay commands go. Game code, input bindings and scripts submit
/// through a route so that they are the same whether the authority is this process
/// (`LocalCommandRoute`) or a remote one (`ReplicationClient` in `//core:bluelava_replication`, which
/// sends the command and predicts it). A route speaks for one participant.
interface CommandRoute
{
    /// Submits `command` for `domainIdentifier`. `target` is an entity of this context's domain or
    /// `EntityReference.init`. `queued` means the authority will apply it later.
    CommandStatus submitCommand(string domainIdentifier, string command, EntityReference target,
        const PropertyValue payload, out string diagnostic);

    /// Entities of `domainIdentifier` in this context that the route's participant may drive.
    EntityReference[] controlledEntities(string domainIdentifier);
}

/// Routes the commands of a local participant to this context's `CommandProcessor`, through the
/// same validation and queue as remote participants' commands.
final class LocalCommandRoute : CommandRoute
{
    private EngineContext engine;
    private ParticipantId participantId;
    private ulong nextSequence;

    this(EngineContext context, ParticipantId participant)
    {
        engine = context;
        participantId = participant;
    }

    ParticipantId participant() const
    {
        return participantId;
    }

    CommandStatus submitCommand(string domainIdentifier, string command, EntityReference target,
        const PropertyValue payload, out string diagnostic)
    {
        ulong ticket;
        return engine.commands().submit(participantId, domainIdentifier, command, target, payload,
            ++nextSequence, ticket, diagnostic);
    }

    EntityReference[] controlledEntities(string domainIdentifier)
    {
        Domain domain;
        if (!engine.domains().lookup(domainIdentifier, domain))
        {
            return null;
        }
        EntityReference[] result;
        foreach (entity; engine.entityControl().controlledBy(participantId))
        {
            if (entity.domainIdentifier == domain.id())
            {
                result ~= entity;
            }
        }
        return result;
    }
}

/// Context-owned authoritative command processing. Local and remote participants submit commands
/// through the same `submit` call. A submission is validated at once against the registered
/// command, the participant's state, domain membership, permission, target control and the
/// payload schema, then queued. Queued commands are validated again and applied in submission order
/// by a Sulfur runtime hook in the update phase that runs before domains update. A command for a
/// domain that is not running stays queued until it runs. Owner-thread only, like the context.
final class CommandProcessor
{
    private EngineContext engine;
    private RegisteredCommand[string] commands;
    private QueuedCommand[] queue;
    private size_t[ulong] queuedPerParticipant;
    private CommandOutcome[ulong] outcomes;
    private ulong[] outcomeOrder;
    private ulong nextTicket = 1;
    private size_t queueLimit = defaultCommandQueueLimit;
    private sulfur_runtime_hook runtimeHook;
    private bool destroyed;

    package this(EngineContext owningContext)
    {
        engine = owningContext;
    }

    /// Registers the update-phase hook. Called once by `EngineContext.create`. Higher hook
    /// priorities run first, so commands apply before the domain manager's update hook (priority 0).
    package sulfur_status attach()
    {
        return engine.registerRuntimeHook(SULFUR_RUNTIME_UPDATE, 100, &applyQueuedCommands,
            cast(void*) this, &runtimeHook);
    }

    /// Registers a command and its handler.
    CommandStatus register(CommandDescriptor descriptor, CommandHandler handler)
    {
        if (!validIdentifier(descriptor.identifier) || handler is null)
        {
            return CommandStatus.invalidArgument;
        }
        if (descriptor.payloadType.length != 0)
        {
            TypeDescriptor type;
            if (!engine.types().lookup(descriptor.payloadType, type) || type.construct is null)
            {
                return CommandStatus.invalidPayload;
            }
        }
        if ((descriptor.identifier in commands) !is null)
        {
            return CommandStatus.duplicateCommand;
        }
        commands[descriptor.identifier.idup] = RegisteredCommand(descriptor, handler);
        return CommandStatus.success;
    }

    /// Commands a participant may have queued at once.
    void setQueueLimit(size_t limit)
    {
        queueLimit = limit == 0 ? defaultCommandQueueLimit : limit;
    }

    /// Validates and queues a command from `participant` for `domainIdentifier`. `target` names
    /// the entity for commands with a target; `payload` is a map of payload property values; the
    /// `clientSequence` is returned with the outcome so the submitter can match it. On `queued`,
    /// `ticket` identifies the command.
    CommandStatus submit(ParticipantId participant, string domainIdentifier, string command,
        EntityReference target, const PropertyValue payload, ulong clientSequence, out ulong ticket,
        out string diagnostic)
    {
        if (destroyed || engine.isDestroyed())
        {
            return CommandStatus.contextDestroyed;
        }
        RegisteredCommand* registered = command in commands;
        if (registered is null)
        {
            diagnostic = "unknown command '" ~ command ~ "'";
            return CommandStatus.unknownCommand;
        }
        Domain domain;
        CommandStatus status = checkSubmitter(*registered, participant, domainIdentifier, target, domain,
            diagnostic);
        if (status != CommandStatus.success)
        {
            return status;
        }
        if (queuedPerParticipant.get(participant.value, 0) >= queueLimit)
        {
            diagnostic = "too many queued commands";
            return CommandStatus.queueFull;
        }
        void* instance;
        status = buildPayload(registered.descriptor, payload, instance, diagnostic);
        if (status != CommandStatus.success)
        {
            return status;
        }
        ticket = nextTicket++;
        queue ~= QueuedCommand(ticket, participant, domainIdentifier.idup, command.idup, target,
            clientSequence, instance);
        ++queuedPerParticipant[participant.value];
        return CommandStatus.queued;
    }

    /// Runs a registered command's handler at once on this context's replica state, ahead of the
    /// authority's result, for client-side prediction. Participant, membership, permission and
    /// control are the authority's to check and are not checked here; the payload schema is.
    /// Nothing is queued or recorded.
    CommandResult predict(string domainIdentifier, string command, EntityReference target,
        const PropertyValue payload, ulong clientSequence)
    {
        if (destroyed || engine.isDestroyed())
        {
            return CommandResult(CommandStatus.contextDestroyed, null);
        }
        RegisteredCommand* registered = command in commands;
        if (registered is null)
        {
            return CommandResult(CommandStatus.unknownCommand, "unknown command '" ~ command ~ "'");
        }
        Domain domain;
        if (!engine.domains().lookup(domainIdentifier, domain))
        {
            return CommandResult(CommandStatus.domainNotFound, "unknown domain '" ~ domainIdentifier ~ "'");
        }
        QueuedCommand item;
        item.command = command;
        string diagnostic;
        CommandStatus status = buildPayload(registered.descriptor, payload, item.payload, diagnostic);
        if (status != CommandStatus.success)
        {
            return CommandResult(status, diagnostic);
        }
        scope (exit) releasePayload(item);
        CommandExecution execution;
        execution.engine = engine;
        execution.domain = domain;
        execution.target = target;
        execution.command = command;
        execution.clientSequence = clientSequence;
        execution.payload = item.payload;
        execution.predicted = true;
        try
        {
            return registered.handler(execution);
        }
        catch (Exception error)
        {
            return CommandResult(CommandStatus.rejected, error.msg);
        }
    }

    /// The result of a recent command, kept for the last `commandOutcomeHistory` commands.
    bool outcome(ulong ticket, out CommandOutcome result) const
    {
        if (const(CommandOutcome)* found = ticket in outcomes)
        {
            result = *found;
            return true;
        }
        return false;
    }

    size_t pendingCount() const
    {
        return queue.length;
    }

    /// Applies queued commands for running domains in submission order. The runtime hook calls
    /// this every update; applications in manual execution may call it directly.
    void applyQueued()
    {
        if (destroyed || engine.isDestroyed() || queue.length == 0)
        {
            return;
        }
        QueuedCommand[] current = queue;
        queue = null;
        QueuedCommand[] waiting;
        foreach (ref item; current)
        {
            Domain domain;
            if (engine.domains().lookup(item.domainIdentifier, domain) &&
                domain.state() != DomainLifecycleState.running)
            {
                waiting ~= item;
                continue;
            }
            apply(item);
        }
        queue = waiting ~ queue;
    }

    /// Removes the hook and drops queued commands. Called by `EngineContext.destroy`.
    package void destroy()
    {
        if (destroyed)
        {
            return;
        }
        destroyed = true;
        if (runtimeHook != 0)
        {
            cast(void) engine.removeRuntimeHook(runtimeHook);
            runtimeHook = 0;
        }
        foreach (ref item; queue)
        {
            releasePayload(item);
        }
        queue = null;
    }

    private void apply(ref QueuedCommand item)
    {
        scope (exit) releasePayload(item);
        auto count = item.participant.value in queuedPerParticipant;
        if (count !is null && *count != 0)
        {
            --*count;
        }
        CommandOutcome result;
        result.ticket = item.ticket;
        result.participant = item.participant;
        result.command = item.command;
        result.clientSequence = item.clientSequence;

        RegisteredCommand* registered = item.command in commands;
        Domain domain;
        if (registered is null)
        {
            result.status = CommandStatus.unknownCommand;
        }
        else
        {
            result.status = checkSubmitter(*registered, item.participant, item.domainIdentifier,
                item.target, domain, result.diagnostic);
        }
        if (result.status == CommandStatus.success)
        {
            CommandExecution execution;
            execution.engine = engine;
            execution.domain = domain;
            execution.participant = item.participant;
            execution.target = item.target;
            execution.command = item.command;
            execution.ticket = item.ticket;
            execution.clientSequence = item.clientSequence;
            execution.payload = item.payload;
            CommandResult decision;
            try
            {
                decision = registered.handler(execution);
            }
            catch (Exception error)
            {
                decision = CommandResult(CommandStatus.rejected, error.msg);
            }
            result.status = decision.status == CommandStatus.applied
                ? CommandStatus.applied : CommandStatus.rejected;
            result.diagnostic = decision.diagnostic;
        }
        record(result);
    }

    private CommandStatus checkSubmitter(const RegisteredCommand registered, ParticipantId participant,
        string domainIdentifier, EntityReference target, out Domain domain, out string diagnostic)
    {
        ParticipantInfo info;
        if (!engine.participants().find(participant, info) || info.state != ParticipantState.joined)
        {
            diagnostic = "the participant has not joined";
            return CommandStatus.participantNotJoined;
        }
        if (!engine.domains().lookup(domainIdentifier, domain))
        {
            diagnostic = "unknown domain '" ~ domainIdentifier ~ "'";
            return CommandStatus.domainNotFound;
        }
        if (!engine.membership().isMember(participant, domainIdentifier))
        {
            diagnostic = "the participant is not a member of '" ~ domainIdentifier ~ "'";
            return CommandStatus.notMember;
        }
        if (registered.descriptor.requiredPermission.length != 0 &&
            !engine.participants().permits(participant, registered.descriptor.requiredPermission))
        {
            diagnostic = "missing permission '" ~ registered.descriptor.requiredPermission ~ "'";
            return CommandStatus.notPermitted;
        }
        final switch (registered.descriptor.target)
        {
        case CommandTarget.none:
            break;
        case CommandTarget.controlledEntity:
        case CommandTarget.ownedEntity:
            Entity entity;
            if (target.domainName != domainIdentifier || target.domainIdentifier != domain.id() ||
                domain.entities().resolve(target, entity) != EntityStatus.success)
            {
                diagnostic = "the target entity does not exist";
                return CommandStatus.entityNotFound;
            }
            bool allowed = registered.descriptor.target == CommandTarget.ownedEntity
                ? engine.entityControl().owner(target) == participant
                : engine.entityControl().canControl(participant, target);
            if (!allowed)
            {
                diagnostic = "the participant does not control the target entity";
                return CommandStatus.notControlled;
            }
            break;
        }
        return CommandStatus.success;
    }

    private CommandStatus buildPayload(const CommandDescriptor descriptor, const PropertyValue payload,
        out void* instance, out string diagnostic)
    {
        if (descriptor.payloadType.length == 0)
        {
            if (payload.kind == PropertyValueKind.map && payload.mapValue.length != 0)
            {
                diagnostic = "the command takes no payload";
                return CommandStatus.invalidPayload;
            }
            return CommandStatus.success;
        }
        if (payload.kind != PropertyValueKind.map)
        {
            diagnostic = "the payload must be a map";
            return CommandStatus.invalidPayload;
        }
        TypeDescriptor type;
        if (!engine.types().lookup(descriptor.payloadType, type))
        {
            diagnostic = "the payload type is no longer registered";
            return CommandStatus.invalidPayload;
        }
        instance = type.construct();
        foreach (ref entry; payload.mapValue)
        {
            TypeRegistrationStatus status = engine.types().setProperty(descriptor.payloadType, instance,
                entry.key, entry.value);
            if (status != TypeRegistrationStatus.success)
            {
                if (type.destroy !is null)
                {
                    type.destroy(instance);
                }
                instance = null;
                diagnostic = "payload property '" ~ entry.key ~ "' is invalid";
                return CommandStatus.invalidPayload;
            }
        }
        return CommandStatus.success;
    }

    private void releasePayload(ref QueuedCommand item)
    {
        if (item.payload is null)
        {
            return;
        }
        RegisteredCommand* registered = item.command in commands;
        TypeDescriptor type;
        if (registered !is null && engine.types().lookup(registered.descriptor.payloadType, type) &&
            type.destroy !is null)
        {
            type.destroy(item.payload);
        }
        item.payload = null;
    }

    private void record(CommandOutcome result)
    {
        outcomes[result.ticket] = result;
        outcomeOrder ~= result.ticket;
        if (outcomeOrder.length > commandOutcomeHistory)
        {
            outcomes.remove(outcomeOrder[0]);
            outcomeOrder = outcomeOrder[1 .. $];
        }
        CommandResultEvent event;
        event.contextIdentifier = engine.id();
        event.participant = result.participant.value;
        event.ticket = result.ticket;
        event.clientSequence = result.clientSequence;
        event.status = result.status;
        cast(void) engine.emitEvent(&commandResultEventType, &event);
    }
}

extern(C) private sulfur_status applyQueuedCommands(sulfur_runtime* runtime,
    const(sulfur_runtime_context)* context, void* user)
{
    try
    {
        (cast(CommandProcessor) user).applyQueued();
        return SULFUR_STATUS_SUCCESS;
    }
    catch (Exception error)
    {
        try
        {
            stderr.writeln("bluelava.core.command: ", error.msg);
        }
        catch (Exception)
        {
        }
        return SULFUR_STATUS_COMPUTE_FAILED;
    }
}
