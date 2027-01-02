// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// Inspecting and editing a running simulation through the session, as the overlay and the Designer do.
module bluelava.player.development.inspection_test;

import bluelava.core.context;
import bluelava.core.domain : Domain;
import bluelava.core.domain_types : DomainConfig, DomainStatus, DomainStepMode;
import bluelava.core.entity_model : Entity, EntityConfig, EntityStatus;
import bluelava.core.module_descriptors;
import bluelava.core.types;
import bluelava.modules.physics.api;
import bluelava.modules.physics.events;
import bluelava.modules.physics.sulfur_provider : sulfurPhysicsModuleDescriptor;
import bluelava.player.development.contacts;
import bluelava.player.development.describe;
import bluelava.player.development.editing;
import bluelava.player.development.inspector;
import bluelava.player.development.session;
import bluelava.core.prefab : PrefabInstantiationResult, PrefabStatus;
import bluelava.core.prefab_model : Prefab, PrefabComponentTemplate, PrefabEntityTemplate, PrefabPropertyValue;
import bluelava.player.development.link;
import std.algorithm.iteration : map;
import std.algorithm.searching : canFind, startsWith;
import std.array : join;
import std.conv : to;
import std.json : JSONValue;

/// Stands in for the overlay, which needs a window.
private final class TestView : DevelopmentView
{
    void delegate() refreshed;

    void refresh()
    {
        if (refreshed !is null)
            refreshed();
    }

    void scriptStopped() {}
    void drawHeld() {}
    void close() {}
}

private TestView testView;

private DevelopmentView openTestView(EngineContext, DevelopmentSession, out string)
{
    return testView = new TestView;
}

private extern(C) sulfur_event_flow countEvent(const(void)*, void* user)
{
    ++*cast(size_t*) user;
    return SULFUR_EVENT_STOP;
}

/// A game whose simulation is paused, and a session that inspects it.
private final class Game
{
    EngineContext context;
    DevelopmentSession session;
    PhysicsCapability physics;
    size_t gameplayEvents;

    this()
    {
        DevelopmentRequest request;
        request.overlay = true;
        session = new DevelopmentSession(request);
        developmentOverlayFactory = &openTestView;
        EngineConfig config;
        config.mode = EngineExecutionMode.manual;
        session.configure(config);
        context = EngineContext.create(config);
        assert(context.modules().registerDescriptor(sulfurPhysicsModuleDescriptor(context)) ==
            ModuleRegistrationStatus.success);
        assert(context.modules().activateCapabilities([physicsCapability]) == ModuleActivationStatus.success);
        physics = cast(PhysicsCapability) context.modules().capabilityProvider(physicsCapability);
        foreach (type; [&physicsCollisionEventType, &physicsContactEventType, &physicsTriggerEventType])
        {
            sulfur_event_subscription subscription;
            assert(context.registerEvent(type, 0, &countEvent, &gameplayEvents, &subscription) ==
                SULFUR_STATUS_SUCCESS);
        }
    }

    Domain domain(string identifier, DomainStepMode mode)
    {
        DomainConfig config;
        config.identifier = config.name = config.description = identifier;
        config.stepMode = mode;
        config.fixedDeltaNanoseconds = 20_000_000;
        config.updateIntervalNanoseconds = 10_000_000;
        Domain created;
        assert(context.domains().create(config, created) == DomainStatus.success);
        return created;
    }

    void begin()
    {
        string error;
        assert(session.attach(context, "test", error), error);
        assert(context.initialize() == SULFUR_STATUS_SUCCESS);
        session.started();
        session.pause();
    }

    /// Holds the paused game once, does `work` and then advances one step.
    void step(scope void delegate() work = null)
    {
        bool done;
        testView.refreshed = {
            if (!session.simulation().held() || done)
                return;
            done = true;
            if (work !is null)
                work();
            assert(session.stepSimulation());
        };
        assert(context.tick() == SULFUR_STATUS_SUCCESS);
        testView.refreshed = null;
        assert(done);
    }

    EditResult edit(InstanceKey key, string component, string property, string text)
    {
        session.edit(PropertyEdit(key, component, property, text));
        return session.lastEdit();
    }

    string shown()
    {
        return describeInstance(context, *session.details()).map!(row => row.text).join("\n");
    }

    void end()
    {
        session.finish();
        context.destroy();
        developmentOverlayFactory = null;
    }
}

private Entity spawn(Domain domain, string name)
{
    EntityConfig config;
    config.name = name;
    Entity entity;
    assert(domain.entities().create(config, entity) == EntityStatus.success);
    return entity;
}

private InstanceKey keyOf(Domain domain, Entity entity)
{
    return InstanceKey(domain.id(), entity.id(), entity.generation());
}

private enum bodyType = componentIdentifierOf!RigidBodyComponent;
private enum colliderType = componentIdentifierOf!ColliderComponent;

private Entity ball(Domain domain, string name, double height)
{
    auto entity = spawn(domain, name);
    RigidBodyComponent body;
    body.y = height;
    body.velocityX = 0.5;
    domain.components().attach(entity.reference(), body);
    domain.components().attach!ColliderComponent(entity.reference());
    return entity;
}

private Entity block(Domain domain, string name, double y, bool trigger)
{
    auto entity = spawn(domain, name);
    RigidBodyComponent body;
    body.motion = PhysicsMotion.staticBody;
    body.y = y;
    ColliderComponent collider;
    collider.shape = PhysicsShape.box;
    collider.halfX = collider.halfZ = 10;
    collider.trigger = trigger;
    domain.components().attach(entity.reference(), body);
    domain.components().attach(entity.reference(), collider);
    return entity;
}

/// The same scene for a game that is inspected and one that is not.
private void furnish(Domain level, out Entity moving, out Entity floor, out Entity zone, out Entity plain)
{
    floor = block(level, "Floor", 0, false);
    zone = block(level, "Zone", 1.5, true);
    moving = ball(level, "Ball", 2.6);
    plain = spawn(level, "Marker");
}

// The inspector shows what the solver did to a ball that falls through a trigger onto a floor, and the ball falls as
// it does without the inspector.
unittest
{
    enum steps = 40;
    PhysicsState expected;
    size_t expectedEvents;
    {
        auto context = EngineContext.create(EngineConfig.init);
        scope (exit) context.destroy();
        assert(context.modules().registerDescriptor(sulfurPhysicsModuleDescriptor(context)) ==
            ModuleRegistrationStatus.success);
        assert(context.modules().activateCapabilities([physicsCapability]) == ModuleActivationStatus.success);
        foreach (type; [&physicsCollisionEventType, &physicsContactEventType, &physicsTriggerEventType])
        {
            sulfur_event_subscription subscription;
            assert(context.registerEvent(type, 0, &countEvent, &expectedEvents, &subscription) ==
                SULFUR_STATUS_SUCCESS);
        }
        DomainConfig config;
        config.identifier = config.name = config.description = "level";
        config.stepMode = DomainStepMode.fixed;
        config.fixedDeltaNanoseconds = 20_000_000;
        Domain level;
        assert(context.domains().create(config, level) == DomainStatus.success);
        Entity moving, floor, zone, plain;
        furnish(level, moving, floor, zone, plain);
        assert(level.start() == DomainStatus.success);
        foreach (step; 0 .. steps)
            assert(level.advanceRealTime(20_000_000) == 1);
        assert(level.completedUpdates() == steps);
        auto physics = cast(PhysicsCapability) context.modules().capabilityProvider(physicsCapability);
        assert(physics.state(moving.reference(), expected) == PhysicsStatus.success);
    }

    auto game = new Game;
    scope (exit) game.end();
    auto level = game.domain("level", DomainStepMode.fixed);
    Entity moving, floor, zone, plain;
    furnish(level, moving, floor, zone, plain);
    assert(level.start() == DomainStatus.success);
    game.begin();

    bool sawTriggerAlone, sawFloor;
    void look()
    {
        game.session.select(keyOf(level, moving));
        auto physics = game.session.details().physics;
        assert(physics.missing is null && physics.step == level.completedUpdates());
        // Nothing changes while the game is paused.
        const string before = game.shown();
        game.session.select(keyOf(level, moving));
        assert(game.shown() == before);
        if (physics.step == 0)
            assert(before.canFind("No step has completed yet."));
        else if (physics.interactions.length == 0)
            assert(before.canFind("Interactions in step " ~ physics.step.to!string) &&
                before.canFind("Physics reported none for this instance."));
        bool floorNow;
        foreach (interaction; physics.interactions)
        {
            assert(interaction.contacts.length != 0);
            if (interaction.otherEntity == zone.id())
                assert(interaction.kind == PhysicsEventKind.trigger);
            else
            {
                assert(interaction.otherEntity == floor.id() && interaction.kind != PhysicsEventKind.trigger);
                // From the ball down to the floor.
                assert(interaction.contacts[0].normal.y < -0.99);
                floorNow = sawFloor = true;
            }
        }
        if (physics.interactions.length != 0 && !floorNow)
        {
            sawTriggerAlone = true;
            assert(before.canFind("with Zone  #" ~ zone.id().to!string));
        }

        // The floor sees the same contact from its side.
        game.session.select(keyOf(level, floor));
        const other = game.session.details().physics;
        assert((other.interactions.length != 0) == floorNow);
        foreach (interaction; other.interactions)
            assert(interaction.otherEntity == moving.id() && interaction.contacts[0].normal.y > 0.99);

        game.session.select(keyOf(level, plain));
        assert(game.shown().canFind("This entity has no physics components.") &&
            !game.shown().canFind("Interactions"));
    }
    foreach (step; 0 .. steps)
        game.step(&look);
    assert(sawTriggerAlone && sawFloor);
    PhysicsState state;
    assert(game.physics.state(moving.reference(), state) == PhysicsStatus.success && state == expected);
    assert(game.gameplayEvents == expectedEvents && expectedEvents != 0);

    // The live body and the settings it started with stay apart.
    game.session.select(keyOf(level, moving));
    assert(game.shown().canFind("y: 2.6 (set), ") && game.shown().canFind("Collider, from its settings:\n    sphere"));

    // What is gone leaves nothing behind.
    const contacts = game.session.details().physics.interactions.length;
    assert(contacts != 0);
    assert(level.entities().destroy(floor.id()) == EntityStatus.success);
    game.session.select(keyOf(level, moving));
    assert(game.shown().canFind("with a removed instance"));
    assert(level.entities().destroy(moving.id()) == EntityStatus.success);
    game.session.select(keyOf(level, moving));
    assert(game.session.details() is null && !game.session.selected().valid());
}

// An event of a step that still runs does not replace the completed step, and a crowded step stays bounded.
unittest
{
    auto context = EngineContext.create(EngineConfig.init);
    scope (exit) context.destroy();
    DomainConfig config;
    config.identifier = config.name = config.description = "level";
    config.stepMode = DomainStepMode.manual;
    Domain level;
    assert(context.domains().create(config, level) == DomainStatus.success);
    auto entity = spawn(level, "Crate");
    assert(level.start() == DomainStatus.success);
    auto watch = new PhysicsWatch;
    assert(watch.attach(context));
    scope (exit) watch.close();
    watch.watch(level.id(), entity.id());
    PhysicsEvent event;
    event.contextIdentifier = level.contextId();
    event.domainIdentifier = level.id();
    event.entityA = entity.id();
    event.generationA = entity.generation();
    event.entityB = 77;
    event.kind = PhysicsEventKind.trigger;
    void send(size_t count)
    {
        foreach (index; 0 .. count)
            assert(context.emitEvent(&physicsTriggerEventType, &event) == SULFUR_STATUS_SUCCESS);
    }

    send(1);
    assert(watch.inspect(level, entity).interactions.length == 0);
    assert(level.advanceManual(1_000) == 1_000);
    auto seen = watch.inspect(level, entity);
    assert(seen.step == 1 && seen.interactions.length == 1 && seen.interactions[0].contacts.length == 0);
    send(3);
    assert(watch.inspect(level, entity).interactions.length == 1);
    assert(level.advanceManual(1_000) == 1_000);
    assert(watch.inspect(level, entity).interactions.length == 3);
    assert(level.advanceManual(1_000) == 1_000);
    assert(watch.inspect(level, entity).interactions.length == 0);

    event.entityA = 76;
    send(maximumStepEvents + 10);
    event.entityA = entity.id();
    send(maximumInteractions + 2);
    assert(level.advanceManual(1_000) == 1_000);
    seen = watch.inspect(level, entity);
    assert(seen.interactions.length == maximumInteractions && seen.unlisted == 2 && seen.dropped == 10);
    watch.keep([level.id() + 1]);
    assert(watch.inspect(level, entity).interactions.length == 0);
}

private PropertyValue number(double value)
{
    PropertyValue result;
    result.kind = PropertyValueKind.floatingPoint;
    result.floatingValue = value;
    return result;
}

// An edit changes one instance of a prefab in the running game and nothing else. Time stands still for it.
unittest
{
    auto game = new Game;
    scope (exit) game.end();
    auto level = game.domain("level", DomainStepMode.fixed);
    auto menu = game.domain("menu", DomainStepMode.variable);
    auto board = game.domain("board", DomainStepMode.manual);
    PropertyValue yes;
    yes.kind = PropertyValueKind.boolean;
    yes.booleanValue = true;
    Prefab crate;
    crate.identifier = crate.displayName = crate.description = "crate";
    PrefabEntityTemplate part;
    part.localId = part.name = part.description = "crate";
    part.components = [PrefabComponentTemplate(bodyType, [PrefabPropertyValue("y", number(5)),
        PrefabPropertyValue("velocityX", number(1))]), PrefabComponentTemplate(colliderType,
        // Instances of it start in the same place, so they must not push each other.
        [PrefabPropertyValue("trigger", yes)])];
    crate.entities = [part];
    assert(game.context.prefabs().register(crate) == PrefabStatus.success);
    Entity make(Domain domain)
    {
        PrefabInstantiationResult made;
        assert(game.context.prefabs().instantiate(domain, "crate", made) == PrefabStatus.success);
        return domain.entities().enumerate()[$ - 1];
    }

    auto first = make(level), second = make(level), other = make(menu);
    foreach (domain; [level, menu, board])
        assert(domain.start() == DomainStatus.success);
    game.begin();
    const key = keyOf(level, first);
    PhysicsState of(Entity entity)
    {
        PhysicsState state;
        assert(game.physics.state(entity.reference(), state) == PhysicsStatus.success);
        return state;
    }

    string clock(Domain domain)
    {
        game.session.select(InstanceKey(domain.id()));
        return describeClock(*game.session.selectedDomain(), game.session.paused());
    }

    foreach (count; 0 .. 5)
        game.step();
    assert(level.completedUpdates() == 5 && menu.completedUpdates() == 5 && board.completedUpdates() == 0);
    game.step({
        assert(clock(level) == "level: fixed clock, steps of 20.000 ms. Paused here at 0.100000 s, step 5. " ~
            "Pause and Step simulation both affect it.", clock(level));
        assert(clock(menu).startsWith("menu: variable clock, ticks at least 10.000 ms apart. Paused here at 0.050000 s, tick 5."),
            clock(menu));
        assert(clock(board).canFind("manual clock. Paused here at 0.000000 s, tick 0.") &&
            clock(board).canFind("Step simulation does not."), clock(board));

        game.session.select(key);
        const before = of(first);
        const ulong time = level.elapsedSimulationNanoseconds();
        auto result = game.edit(key, bodyType, "x", "4");
        assert(result.applied && result.message == "x is now 4.", result.message);
        // Only x moved, from where the body is and not from where it started.
        PhysicsState moved = before;
        moved.pose.position.x = 4;
        assert(of(first).pose == moved.pose && of(first).velocity == before.velocity);
        assert(game.edit(key, bodyType, "velocityY", "3").applied);
        assert(of(first).velocity == PhysicsVector(before.velocity.x, 3, before.velocity.z));
        assert(game.edit(key, bodyType, "mass", "2.5").applied);
        assert(level.elapsedSimulationNanoseconds() == time && level.completedUpdates() == 5);
        assert(game.session.details().components[0].properties[0].value == "dynamicBody");
    });
    // The step used the values and the clock shows it.
    assert(level.completedUpdates() == 6);
    assert(of(first).pose.position.x > 4 && of(first).velocity.y > 2.5 && of(first).pose.position.y > of(second).pose.position.y);
    assert(of(second).pose.position.x < 0.2 && of(other).pose.position.x < 0.2);
    assert(level.components().get!RigidBodyComponent(second.reference()).mass == 1);
    assert(menu.components().get!RigidBodyComponent(other.reference()).mass == 1);
    // The prefab keeps its values, as a fresh run does.
    auto fresh = make(level);
    assert(level.components().get!RigidBodyComponent(fresh.reference()).mass == 1 &&
        level.components().get!RigidBodyComponent(fresh.reference()).y == 5);

    // A value the solver would refuse leaves the instance and the game as they were.
    game.step({
        game.session.select(key);
        const body = *level.components().get!RigidBodyComponent(first.reference());
        const collider = *level.components().get!ColliderComponent(first.reference());
        const state = of(first);
        foreach (attempt; [["mass", "-1"], ["mass", "heavy"], ["mass", "nan"], ["inertiaX", "-1"], ["motion", "2"],
                ["rotationX", "1.5"], ["continuous", "true"], ["authoredBody", "Ball"],
                ["nothing", "1"]])
        {
            auto result = game.edit(key, bodyType, attempt[0], attempt[1]);
            assert(!result.applied && result.message.canFind("was not changed"), attempt.to!string);
        }
        foreach (attempt; [["radius", "0"], ["radius", "-1"], ["shape", "triangleMesh"], ["shape", "circle"],
                ["resource", "missing"], ["layers", "-1"]])
            assert(!game.edit(key, colliderType, attempt[0], attempt[1]).applied, attempt.to!string);
        assert(!game.edit(key, "no.such.component", "x", "1").applied);
        assert(*level.components().get!RigidBodyComponent(first.reference()) == body);
        assert(*level.components().get!ColliderComponent(first.reference()) == collider);
        assert(of(first) == state);
        assert(game.edit(key, colliderType, "radius", "0.25").applied);
    });
    game.step({
        assert(game.edit(keyOf(level, second), bodyType, "angularZ", "1").applied);
    });
    game.step({
        // A rotation stays a rotation.
        const spinning = keyOf(level, second);
        auto result = game.edit(spinning, bodyType, "rotationZ", "0.6");
        assert(result.applied && result.message.canFind("other rotation values"), result.message);
        const pose = of(second).pose;
        assert(pose.rotationZ > 0.5999 && pose.rotationZ < 0.6001 && pose.rotationW > 0.7999 && pose.rotationW < 0.8001);
    });

    // Nothing reaches an instance, or a domain, that took the place of the one that was meant.
    assert(level.entities().destroy(first.id()) == EntityStatus.success);
    auto replacement = make(level);
    game.step({
        assert(game.edit(key, bodyType, "mass", "9").message.canFind("The instance was removed."));
    });
    assert(level.components().get!RigidBodyComponent(replacement.reference()).mass == 1);
    const gone = keyOf(menu, other);
    assert(menu.destroy() == DomainStatus.success);
    menu = game.domain("menu", DomainStepMode.variable);
    other = make(menu);
    assert(menu.start() == DomainStatus.success);
    game.step({
        assert(game.edit(gone, bodyType, "mass", "9").message.canFind("Its domain is gone."));
        game.session.select(InstanceKey(gone.domain));
        assert(game.session.selectedDomain() is null && game.session.selected() == InstanceKey.init);
    });
    assert(menu.components().get!RigidBodyComponent(other.reference()).mass == 1);

    // While the game runs, an edit waits for the next tick.
    const running = keyOf(level, second);
    game.session.select(running);
    game.session.resume();
    assert(game.edit(running, bodyType, "mass", "7").message is null);
    assert(level.components().get!RigidBodyComponent(second.reference()).mass == 1);
    assert(game.context.tick() == SULFUR_STATUS_SUCCESS);
    assert(level.components().get!RigidBodyComponent(second.reference()).mass == 7 && game.session.lastEdit().applied);
}

// A connected Designer uses the same selection and the same edits, and commands for an earlier run do nothing.
unittest
{
    auto game = new Game;
    scope (exit) game.end();
    auto level = game.domain("level", DomainStepMode.fixed);
    auto moving = ball(level, "Ball", 3);
    assert(level.start() == DomainStatus.success);
    game.begin();
    auto link = new DesignerLink(game.session);
    scope (exit) link.close();
    string command(string name, string run, string mass = null)
    {
        JSONValue value = ["command": JSONValue(name), "run": JSONValue(run), "domain": JSONValue(level.id()),
            "entity": JSONValue(moving.id()), "generation": JSONValue(moving.generation()),
            "component": JSONValue(bodyType), "property": JSONValue("mass"), "text": JSONValue(mass)];
        return value.toString();
    }

    game.step({
        assert(link.inspect(`{"command":"inspect","on":true,"filter":"bal"}`));
        assert(!link.inspect(`{"command":"pause"}`) && !link.inspect("broken"));
        assert(describeInstances(game.session, "bal")["domains"][0]["instances"].array.length == 1);
        assert(describeInstances(game.session, "crate")["domains"][0]["instances"].array.length == 0);
        assert(link.inspect(command("select", "earlier")) && game.session.details() is null);
        assert(link.inspect(command("select", link.run)) && game.session.details() !is null);
        assert(link.inspect(command("edit", "earlier", "4")));
        auto shown = describeInspection(game.session);
        assert(!shown["editApplied"].boolean && shown["editMessage"].str.canFind("earlier run"));
        assert(link.inspect(command("edit", link.run, "4")));
        shown = describeInspection(game.session);
        assert(shown["editApplied"].boolean && shown["editMessage"].str == "mass is now 4.");
        assert(shown["clock"].str.startsWith("level: fixed clock"));
        bool found;
        foreach (row; shown["rows"].array)
            if ("property" in row && row["property"].str == "mass")
                found = row["text"].str == "mass: 4" && row["input"].str == "4" && row["editable"].boolean;
        assert(found, shown["rows"].toString());
    });
    assert(level.components().get!RigidBodyComponent(moving.reference()).mass == 4);
}
