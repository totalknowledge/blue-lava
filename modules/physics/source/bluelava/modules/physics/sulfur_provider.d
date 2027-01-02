// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.physics.sulfur_provider;

import bluelava.core.scripting : ScriptBindingProvider, ScriptBindings, ScriptingConfig;
import bluelava.modules.physics.script : ScriptPhysicsApi, physicsScriptEvents;
import bluelava.core.context : EngineContext;
import bluelava.core.development : ComponentSettings, ProfileScope, ProfileSection;
import bluelava.core.component_pool : ComponentLifecycleEvent, ComponentLifecycleEventKind, componentLifecycleEventType;
import bluelava.core.domain : Domain;
import bluelava.core.entity_model : Entity, EntityReference, EntityLifecycleState,
    EntityLifecycleEvent, EntityLifecycleEventKind, entityLifecycleEventType, PersistentEntityId;
import bluelava.core.module_descriptors;
import bluelava.core.persistence;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind, TypeRegistrationStatus, componentIdentifierOf;
import bluelava.modules.physics.api;
public import bluelava.modules.physics.events;
import bluelava.sulfur.native;
import std.json : JSONType, JSONValue, parseJSON;
import std.stdio : stderr;
import std.string : fromStringz;

version (BlueLavaPhysicsScene)
{
    import bluelava.modules.scene.api : SceneCapability, SceneInstanceHandle, SceneNode, sceneCapability;
    import bluelava.modules.scene.entity_api;
    import bluelava.modules.scene.sulfur_provider;
}

enum sulfurPhysicsModuleIdentifier = "bluelava.physics.sulfur";


ModuleDescriptor sulfurPhysicsModuleDescriptor(EngineContext context)
{
    ModuleDescriptor descriptor;
    descriptor.identifier = sulfurPhysicsModuleIdentifier;
    descriptor.displayName = "Sulfur Physics";
    descriptor.description = "Domain rigid-body simulation";
    descriptor.semanticVersion = ModuleVersion(1, 0, 0);
    descriptor.providedCapabilities = [physicsCapability];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.sharedEnvironment];
    descriptor.instanceFactory = () => new SulfurPhysicsModule(context);
    return descriptor;
}

private sulfur_vec3d nativeVector(PhysicsVector value)
{
    return sulfur_vec3d(value.x, value.y, value.z);
}

private PhysicsVector vector(sulfur_vec3d value)
{
    return PhysicsVector(value.x, value.y, value.z);
}

private sulfur_physics_pose nativePose(PhysicsPose value)
{
    return sulfur_physics_pose(nativeVector(value.position),
        sulfur_quatd(value.rotationX, value.rotationY, value.rotationZ, value.rotationW));
}

private PhysicsPose pose(sulfur_physics_pose value)
{
    return PhysicsPose(vector(value.position), value.rotation.x, value.rotation.y,
        value.rotation.z, value.rotation.w);
}

private PhysicsStatus statusOf(sulfur_status status)
{
    switch (status)
    {
        case SULFUR_STATUS_SUCCESS: return PhysicsStatus.success;
        case SULFUR_STATUS_INVALID_ARGUMENT, SULFUR_STATUS_INVALID_RANGE: return PhysicsStatus.invalid;
        case SULFUR_STATUS_UNSUPPORTED: return PhysicsStatus.unavailable;
        default: return PhysicsStatus.failed;
    }
}

private bool succeeded(sulfur_status status)
{
    if (status == SULFUR_STATUS_SUCCESS)
        return true;
    stderr.writeln(sulfurPhysicsModuleIdentifier, ": ", fromStringz(sulfur_status_string(status)));
    return false;
}

private bool shapeOf(ColliderComponent collider, scope const(JSONValue)* data, out sulfur_physics_shape native)
{
    native.local = nativePose(PhysicsPose(PhysicsVector(collider.x, collider.y, collider.z),
        collider.rotationX, collider.rotationY, collider.rotationZ, collider.rotationW));
    switch (collider.shape)
    {
        case PhysicsShape.sphere:
            native.kind = SULFUR_PHYSICS_SPHERE;
            native.radius = collider.radius;
            break;
        case PhysicsShape.circle:
            native.kind = SULFUR_PHYSICS_CIRCLE;
            native.radius = collider.radius;
            break;
        case PhysicsShape.box:
            native.kind = SULFUR_PHYSICS_BOX;
            native.half_extents = sulfur_vec3d(collider.halfX, collider.halfY, collider.halfZ);
            break;
        case PhysicsShape.capsule:
            native.kind = SULFUR_PHYSICS_CAPSULE;
            native.capsule.radius = collider.radius;
            native.capsule.half_length = collider.halfY;
            break;
        case PhysicsShape.plane:
            native.kind = SULFUR_PHYSICS_PLANE;
            native.plane.normal = sulfur_vec3d(collider.normalX, collider.normalY, collider.normalZ);
            native.plane.offset = collider.planeOffset;
            break;
        case PhysicsShape.convexHull, PhysicsShape.triangleMesh:
            if (data is null)
                return false;
            if (auto terrain = "heightfield" in data.object)
            {
                import bluelava.core.terrain : Heightfield;
                auto field = Heightfield.parse(*terrain);
                auto samples = new sulfur_vec3d[field.heights.length];
                foreach (index, ref sample; samples)
                {
                    auto point = field.vertex(cast(int) (index % field.columns), cast(int) (index / field.columns));
                    sample = sulfur_vec3d(point[0], point[1], point[2]);
                }
                auto triangles = field.indices();
                native.kind = SULFUR_PHYSICS_TRIANGLE_MESH;
                native.mesh.vertices = samples.ptr;
                native.mesh.vertex_count = cast(uint) samples.length;
                native.mesh.indices = triangles.ptr;
                native.mesh.index_count = cast(uint) triangles.length;
                break;
            }
            auto vertexData = "vertices" in data.object;
            if (vertexData is null || vertexData.array.length > uint.max)
                return false;
            auto vertices = new sulfur_vec3d[vertexData.array.length];
            foreach (index, ref vertex; vertexData.array)
            {
                auto coordinates = vertex.array;
                if (coordinates.length != 3)
                    return false;
                vertices[index] = sulfur_vec3d(number(coordinates[0]), number(coordinates[1]), number(coordinates[2]));
            }
            if (collider.shape == PhysicsShape.convexHull)
            {
                native.kind = SULFUR_PHYSICS_CONVEX_HULL;
                native.hull.vertices = vertices.ptr;
                native.hull.vertex_count = cast(uint) vertices.length;
                break;
            }
            auto indexData = "indices" in data.object;
            if (indexData is null || indexData.array.length > uint.max)
                return false;
            auto indices = new uint[indexData.array.length];
            foreach (index, ref value; indexData.array)
            {
                auto vertex = value.integer;
                if (vertex < 0 || cast(ulong) vertex >= vertices.length)
                    return false;
                indices[index] = cast(uint) vertex;
            }
            native.kind = SULFUR_PHYSICS_TRIANGLE_MESH;
            native.mesh.vertices = vertices.ptr;
            native.mesh.vertex_count = cast(uint) vertices.length;
            native.mesh.indices = indices.ptr;
            native.mesh.index_count = cast(uint) indices.length;
            break;
        default: return false;
    }
    return true;
}

private struct Body
{
    EntityReference entity;
    sulfur_physics_body native;
    RigidBodyComponent definition;
    ColliderComponent collider;
    PhysicalMaterialComponent material;
    version (BlueLavaPhysicsScene)
    {
        SceneInstanceHandle scene;
        SceneInstanceHandle authoredScene;
        uint occurrence;
        string authority;
    }
}

private struct Joint
{
    sulfur_physics_joint native;
    sulfur_physics_body first, second;
    PhysicsConstraintComponent definition;
}

private final class World
{
    EngineContext engine;
    Domain domain;
    sulfur_physics_world* native;
    double secondsPerUnit;
    Body[ulong] bodies;
    EntityReference[sulfur_physics_body] entities;
    Joint[ulong] joints;
    sulfur_status eventStatus;
    QueuedPhysicsEvent[] overflow;
    version (BlueLavaPhysicsScene)
    {
        sulfur_scene_physics* bridge;
        int[3] axes;
        bool adoptsSceneAxes;
    }

    void publish(PhysicsEventKind kind, const ref sulfur_physics_event nativeEvent)
    {
        auto first = nativeEvent.manifold.a in entities;
        auto second = nativeEvent.manifold.b in entities;
        if (first is null || second is null)
            return;
        PhysicsEvent event;
        event.contextIdentifier = domain.contextId();
        event.domainIdentifier = domain.id();
        event.entityA = first.entityIdentifier;
        event.entityB = second.entityIdentifier;
        event.generationA = first.generation;
        event.generationB = second.generation;
        event.kind = kind;
        event.phase = cast(PhysicsPhase) nativeEvent.phase;
        event.time = nativeEvent.time;
        event.contactCount = nativeEvent.manifold.count;
        foreach (i; 0 .. event.contactCount)
        {
            const auto contact = nativeEvent.manifold.contacts[i];
            event.contacts[i] = PhysicsContact(vector(contact.point), vector(contact.normal),
                contact.penetration, contact.normal_impulse, contact.shape_a, contact.shape_b);
        }
        const(sulfur_event_type)* type;
        final switch (kind)
        {
            case PhysicsEventKind.collision: type = &physicsCollisionEventType; break;
            case PhysicsEventKind.contact: type = &physicsContactEventType; break;
            case PhysicsEventKind.trigger: type = &physicsTriggerEventType; break;
        }
        if (overflow.length != 0)
        {
            buffer(type, event);
            return;
        }
        auto status = engine.enqueueEvent(type, &event);
        if (status == SULFUR_STATUS_RESOURCE_BUSY)
            buffer(type, event);
        else if (eventStatus == SULFUR_STATUS_SUCCESS)
            eventStatus = status;
    }

    /// Holds a contact event until the runtime queue has room again. The queue is bounded, and a
    /// physics step can publish more events than remain before the next dispatch.
    private void buffer(const(sulfur_event_type)* type, const ref PhysicsEvent event)
    {
        if (overflow.length == overflow.capacity)
            overflow.reserve(overflow.length < 256 ? 256 : overflow.length * 2);
        overflow ~= QueuedPhysicsEvent(type, event);
    }

    /// Moves buffered contact events into the runtime queue, dispatching whenever the queue is full.
    /// Then dispatches what this step published so the next fixed step starts with room.
    bool flushEvents()
    {
        size_t index;
        while (index < overflow.length)
        {
            auto status = engine.enqueueEvent(overflow[index].type, &overflow[index].event);
            if (status == SULFUR_STATUS_RESOURCE_BUSY)
            {
                auto dispatched = engine.dispatchEvents(size_t.max);
                if (dispatched != SULFUR_STATUS_SUCCESS)
                {
                    if (eventStatus == SULFUR_STATUS_SUCCESS)
                        eventStatus = dispatched;
                    overflow = overflow[index .. $];
                    return false;
                }
                status = engine.enqueueEvent(overflow[index].type, &overflow[index].event);
                if (status == SULFUR_STATUS_RESOURCE_BUSY)
                {
                    if (eventStatus == SULFUR_STATUS_SUCCESS)
                        eventStatus = status;
                    overflow = overflow[index .. $];
                    return false;
                }
            }
            if (status != SULFUR_STATUS_SUCCESS)
            {
                if (eventStatus == SULFUR_STATUS_SUCCESS)
                    eventStatus = status;
                overflow = overflow[index .. $];
                return false;
            }
            ++index;
        }
        overflow.length = 0;
        auto dispatched = engine.dispatchEvents(size_t.max);
        if (dispatched != SULFUR_STATUS_SUCCESS)
        {
            if (eventStatus == SULFUR_STATUS_SUCCESS)
                eventStatus = dispatched;
            return false;
        }
        return true;
    }
}

private struct QueuedPhysicsEvent
{
    const(sulfur_event_type)* type;
    PhysicsEvent event;
}

private extern(C) sulfur_event_flow forwardEvent(PhysicsEventKind kind)(const(void)* payload, void* user)
{
    (cast(World) user).publish(kind, *cast(const(sulfur_physics_event)*) payload);
    return SULFUR_EVENT_CONTINUE;
}

version (BlueLavaPhysicsScene)
{
    private struct AuthoredBodyImport
    {
        sulfur_physics_world* world;
        sulfur_physics_world_configuration config;
        string collectionName;
        string bodyName;
        bool matchingCollection;
        bool matchingUnits;
        bool found;
        sulfur_physics_motion motion;
        sulfur_physics_body body;
    }

    private extern(C) sulfur_status visitCollection(void* user,
        const(sulfur_scene_document_physics_collection)* collection)
    {
        auto request = cast(AuthoredBodyImport*) user;
        request.matchingCollection = request.collectionName.length == 0 ||
            (collection.name !is null && request.collectionName == fromStringz(collection.name));
        request.matchingUnits = collection.axes == request.config.axes &&
            collection.meters_per_unit == request.config.meters_per_unit &&
            collection.kilograms_per_unit == request.config.kilograms_per_unit &&
            request.config.seconds_per_unit == 1;
        return SULFUR_STATUS_SUCCESS;
    }

    private extern(C) sulfur_status visitBody(void* user, const(char)* name,
        const(sulfur_physics_body_description)* description)
    {
        auto request = cast(AuthoredBodyImport*) user;
        if (!request.matchingCollection || name is null || request.bodyName != fromStringz(name))
            return SULFUR_STATUS_SUCCESS;
        if (request.found || !request.matchingUnits)
            return SULFUR_STATUS_INVALID_ARGUMENT;
        request.found = true;
        request.motion = description.motion;
        return sulfur_physics_body_add(request.world, cast(sulfur_physics_body_description*) description, &request.body);
    }
}

private final class SulfurPhysicsModule : EngineModule, ScriptBindingProvider, ModuleLifecycle, DomainModule, PhysicsCapability, PersistenceParticipant, ComponentSettings
{
    private struct PendingBodyRestore
    {
        string domainName;
        ulong entityId;
        PhysicsState state;
    }

    private EngineContext engine;
    private sulfur_physics_context* native;
    private World[ulong] worlds;
    private sulfur_event_subscription entitySubscription, componentSubscription;
    private PhysicsVector[string] pendingGravityRestore;
    private int[3][string] pendingAxesRestore;
    private PendingBodyRestore[] pendingBodyRestores;
    version (BlueLavaPhysicsScene)
        private sulfur_event_subscription sceneDestroying;

    this(EngineContext engine) { this.engine = engine; }

    ScriptBindings scriptBindings(const ScriptingConfig config)
    {
        return ScriptBindings((new ScriptPhysicsApi(engine)).functions(), physicsScriptEvents());
    }

    bool initializeModule()
    {
        foreach (T; AliasTypes)
            if (engine.types().register!T(sulfurPhysicsModuleIdentifier) != TypeRegistrationStatus.success)
                return false;
        version (BlueLavaPhysicsScene)
            if (!succeeded(engine.registerEvent(&sceneInstanceDestroyingEventType, 0,
                &beforeSceneDestroyed, cast(void*) this, &sceneDestroying)))
                return false;
        return succeeded(engine.registerEvent(&entityLifecycleEventType, 0, &followEntity,
            cast(void*) this, &entitySubscription)) &&
            succeeded(engine.registerEvent(&componentLifecycleEventType, 0, &followComponent,
                cast(void*) this, &componentSubscription)) &&
            succeeded(sulfur_physics_context_create(&native));
    }

    import std.meta : AliasSeq;
    private alias AliasTypes = AliasSeq!(RigidBodyComponent, ColliderComponent,
        PhysicalMaterialComponent, PhysicsConstraintComponent);

    bool startModule() { return true; }
    bool executeModule(ulong delta) { return true; }
    void shutdownModule() {}
    void destroyModule()
    {
        version (BlueLavaPhysicsScene)
            if (sceneDestroying != sulfur_event_subscription.init)
                cast(void) engine.unregisterEvent(sceneDestroying);
        if (entitySubscription != 0)
            cast(void) engine.unregisterEvent(entitySubscription);
        if (componentSubscription != 0)
            cast(void) engine.unregisterEvent(componentSubscription);
        sulfur_physics_context_destroy(native);
        native = null;
    }

    private extern(C) static sulfur_event_flow followEntity(const(void)* payload, void* user)
    {
        auto event = cast(const(EntityLifecycleEvent)*) payload;
        auto provider = cast(SulfurPhysicsModule) user;
        if (event.kind == EntityLifecycleEventKind.deactivated || event.kind == EntityLifecycleEventKind.destroyed)
            provider.detachEntity(event.contextIdentifier, event.domainIdentifier,
                event.entityIdentifier, event.generation);
        return SULFUR_EVENT_CONTINUE;
    }

    private extern(C) static sulfur_event_flow followComponent(const(void)* payload, void* user)
    {
        auto event = cast(const(ComponentLifecycleEvent)*) payload;
        auto provider = cast(SulfurPhysicsModule) user;
        if (event.kind == ComponentLifecycleEventKind.removed)
        {
            auto type = event.typeIdentifier();
            if (type == componentIdentifierOf!RigidBodyComponent || type == componentIdentifierOf!ColliderComponent)
                provider.detachEntity(event.contextIdentifier, event.domainIdentifier,
                    event.entityIdentifier, event.entityGeneration, type == componentIdentifierOf!ColliderComponent);
        }
        return SULFUR_EVENT_CONTINUE;
    }

    private void detachEntity(ulong context, ulong domain, ulong id, uint generation, bool colliderOnly = false)
    {
        auto world = worldFor(domain);
        if (world is null || world.domain.contextId() != context)
            return;
        auto body = id in world.bodies;
        if (body !is null && body.entity.generation == generation &&
            (!colliderOnly || body.definition.authoredBody.length == 0))
            cast(void) removeBody(world, id);
    }

    private bool setting(Domain domain, string name, out PropertyValue value)
    {
        string key = physicsCapability ~ ".";
        return engine.configuration().get(key ~ domain.identifier() ~ "." ~ name, value) ||
            engine.configuration().get(key ~ name, value);
    }

    private bool configure(Domain domain, out sulfur_physics_world_configuration config, out bool adoptsSceneAxes)
    {
        PropertyValue option;
        auto dimension = SULFUR_PHYSICS_3D;
        if (setting(domain, "dimension", option))
        {
            if (option.kind != PropertyValueKind.unsignedInteger ||
                (option.unsignedValue != 2 && option.unsignedValue != 3))
                return false;
            if (option.unsignedValue == 2)
                dimension = SULFUR_PHYSICS_2D;
        }
        config = sulfur_physics_world_defaults(dimension);
        config.fixed_step = 0;
        if (setting(domain, "precision", option))
        {
            if (option.kind != PropertyValueKind.unsignedInteger ||
                (option.unsignedValue != 32 && option.unsignedValue != 64))
                return false;
            config.precision = option.unsignedValue == 32 ? SULFUR_PHYSICS_FLOAT32 : SULFUR_PHYSICS_FLOAT64;
        }
        bool explicitAxes;
        foreach (i, name; ["rightAxis", "upAxis", "frontAxis"])
        {
            if (!setting(domain, name, option))
                continue;
            if (option.kind != PropertyValueKind.signedInteger ||
                option.signedValue < -3 || option.signedValue > 3)
                return false;
            explicitAxes = true;
            config.axes[i] = cast(int) option.signedValue;
        }
        version (BlueLavaPhysicsScene)
        {
            adoptsSceneAxes = dimension == SULFUR_PHYSICS_3D && !explicitAxes;
            if (adoptsSceneAxes)
                adoptSceneAxes(domain, config);
        }
        foreach (name, field; [
            "gravityX": &config.gravity.x, "gravityY": &config.gravity.y, "gravityZ": &config.gravity.z,
            "metersPerUnit": &config.meters_per_unit, "kilogramsPerUnit": &config.kilograms_per_unit,
            "secondsPerUnit": &config.seconds_per_unit, "contactTolerance": &config.contact_tolerance,
            "sleepTime": &config.sleep_time, "sleepLinearSpeed": &config.sleep_linear_speed,
            "sleepAngularSpeed": &config.sleep_angular_speed])
        {
            if (!setting(domain, name, option))
                continue;
            if (option.kind != PropertyValueKind.floatingPoint)
                return false;
            *field = option.floatingValue;
        }
        foreach (name, field; ["substeps": &config.substeps, "solverIterations": &config.solver_iterations,
            "ccdIterations": &config.ccd_iterations])
        {
            if (!setting(domain, name, option))
                continue;
            if (option.kind != PropertyValueKind.unsignedInteger || option.unsignedValue > uint.max)
                return false;
            *field = cast(uint) option.unsignedValue;
        }
        return true;
    }

    version (BlueLavaPhysicsScene)
    private void adoptSceneAxes(Domain domain, ref sulfur_physics_world_configuration config)
    {
        auto provider = engine.modules().capabilityProvider(sceneCapability);
        auto scene = cast(SceneCapability) provider;
        auto access = cast(SulfurSceneAccess) provider;
        if (scene is null || access is null)
            return;
        int[3] sharedAxes;
        foreach (handle; scene.instances(domain.identifier()))
        {
            auto instance = access.nativeInstance(handle);
            sulfur_scene_axes axes;
            double unit;
            if (sulfur_scene_instance_get_axes(instance, &axes, &unit) != SULFUR_STATUS_SUCCESS)
                return;
            int[3] presented = [nativeAxis(axes.right), nativeAxis(axes.up), nativeAxis(axes.front)];
            if (presented[0] == 0 || presented[1] == 0 || presented[2] == 0 ||
                (sharedAxes[0] != 0 && sharedAxes != presented))
                return;
            sharedAxes = presented;
        }
        if (sharedAxes[0] != 0)
            convertAxes(config, sharedAxes);
    }

    version (BlueLavaPhysicsScene)
    private static void convertAxes(ref sulfur_physics_world_configuration config, int[3] axes)
    {
        sulfur_mat4d conversion;
        if (axes != config.axes &&
            sulfur_coordinate_axes_transform_f64(config.axes.ptr, axes.ptr, 1, &conversion) == SULFUR_STATUS_SUCCESS)
        {
            config.gravity = sulfur_transform_direction_f64(conversion, config.gravity);
            config.axes = axes;
        }
    }

    version (BlueLavaPhysicsScene)
    private bool restoreAxes(World world, int[3] axes)
    {
        if (!world.adoptsSceneAxes || axes == world.axes)
            return true;
        foreach (id; world.joints.keys)
            if (!removeJoint(world, id))
                return false;
        foreach (id; world.bodies.keys)
            if (!removeBody(world, id))
                return false;
        sulfur_physics_world_configuration config;
        bool adoptsSceneAxes;
        if (!configure(world.domain, config, adoptsSceneAxes))
            return false;
        convertAxes(config, axes);
        if (config.axes != axes)
            return false;
        sulfur_scene_physics_destroy(world.bridge);
        world.bridge = null;
        sulfur_physics_world_destroy(world.native);
        world.native = null;
        return createNativeWorld(world, config);
    }

    bool initializeDomain(void* handle)
    {
        auto domain = cast(Domain) handle;
        auto world = new World;
        world.domain = domain;
        world.engine = engine;
        sulfur_physics_world_configuration config;
        bool adoptsSceneAxes;
        if (!configure(domain, config, adoptsSceneAxes))
        {
            stderr.writeln(sulfurPhysicsModuleIdentifier, ": invalid configuration for ", domain.identifier());
            return false;
        }
        version (BlueLavaPhysicsScene)
            world.adoptsSceneAxes = adoptsSceneAxes;
        if (!createNativeWorld(world, config))
            return false;
        worlds[domain.id()] = world;
        return true;
    }

    private bool createNativeWorld(World world, ref sulfur_physics_world_configuration config)
    {
        if (!succeeded(sulfur_physics_world_create(native, &config, &world.native)))
            return false;
        world.secondsPerUnit = config.seconds_per_unit;
        version (BlueLavaPhysicsScene)
            world.axes = config.axes;
        auto events = sulfur_physics_world_events(world.native);
        sulfur_event_subscription subscription;
        if (!succeeded(sulfur_event_on(events, sulfur_physics_collision_event_type(), 0,
                &forwardEvent!(PhysicsEventKind.collision), cast(void*) world, &subscription)) ||
            !succeeded(sulfur_event_on(events, sulfur_physics_contact_event_type(), 0,
                &forwardEvent!(PhysicsEventKind.contact), cast(void*) world, &subscription)) ||
            !succeeded(sulfur_event_on(events, sulfur_physics_trigger_event_type(), 0,
                &forwardEvent!(PhysicsEventKind.trigger), cast(void*) world, &subscription)))
        {
            sulfur_physics_world_destroy(world.native);
            world.native = null;
            return false;
        }
        return true;
    }

    bool startDomain(void* handle) { return synchronize(worldFor((cast(Domain) handle).id())); }
    bool pauseDomain(void* handle) { return true; }
    bool resumeDomain(void* handle) { return true; }
    bool stopDomain(void* handle) { return true; }
    void destroyDomain(void* handle)
    {
        auto id = (cast(Domain) handle).id();
        auto world = worldFor(id);
        if (world is null)
            return;
        version (BlueLavaPhysicsScene)
            sulfur_scene_physics_destroy(world.bridge);
        sulfur_physics_world_destroy(world.native);
        worlds.remove(id);
    }

    bool fixedUpdateDomain(void* handle, ulong delta) { return step(cast(Domain) handle, delta); }
    bool variableUpdateDomain(void* handle, ulong delta) { return step(cast(Domain) handle, delta); }

    private World worldFor(ulong domain)
    {
        auto world = domain in worlds;
        return world is null ? null : *world;
    }

    private bool step(Domain domain, ulong delta)
    {
        auto profiled = ProfileScope(engine.development.profiler, ProfileSection.physics);
        auto world = worldFor(domain.id());
        if (!synchronize(world))
            return false;
        if (delta == 0)
            return true;
        double seconds = delta / 1_000_000_000.0;
        version (BlueLavaPhysicsScene)
        {
            auto scene = cast(SulfurSceneAccess) engine.modules().capabilityProvider(sceneCapability);
            if (world.bridge !is null && !succeeded(sulfur_scene_physics_pull_evaluated(world.bridge,
                domain.elapsedSimulationNanoseconds() / 1_000_000_000.0, seconds / world.secondsPerUnit,
                scene is null ? null : &evaluateDocument, cast(void*) scene)))
                return false;
        }
        world.eventStatus = SULFUR_STATUS_SUCCESS;
        auto stepped = succeeded(sulfur_physics_world_step_seconds(world.native, seconds, null));
        auto flushed = world.flushEvents();
        if (!stepped || !flushed || !succeeded(world.eventStatus))
            return false;
        version (BlueLavaPhysicsScene)
            if (world.bridge !is null && !succeeded(sulfur_scene_physics_push(world.bridge)))
                return false;
        return true;
    }

    private bool removeBody(World world, ulong id)
    {
        auto body = id in world.bodies;
        if (body is null)
            return true;
        version (BlueLavaPhysicsScene)
            if (body.scene.isValid() && !succeeded(sulfur_scene_physics_unbind(world.bridge, body.native)))
                return false;
        foreach (jointId; world.joints.keys)
            if (world.joints[jointId].first == body.native || world.joints[jointId].second == body.native)
                if (!removeJoint(world, jointId))
                    return false;
        if (!succeeded(sulfur_physics_body_remove(world.native, body.native)))
            return false;
        world.entities.remove(body.native);
        world.bodies.remove(id);
        return true;
    }

    private bool removeJoint(World world, ulong id)
    {
        auto joint = id in world.joints;
        if (joint is null)
            return true;
        if (!succeeded(sulfur_physics_joint_remove(world.native, joint.native)))
            return false;
        world.joints.remove(id);
        return true;
    }

    private bool synchronize(World world)
    {
        auto components = world.domain.components();
        auto active = components.queryEntities([componentIdentifierOf!RigidBodyComponent]);
        bool[ulong] present;
        foreach (entity; active)
        {
            auto reference = entity.reference();
            auto definition = components.get!RigidBodyComponent(reference);
            if (definition.authoredBody.length == 0 && !components.has!ColliderComponent(reference))
                continue;
            present[reference.entityIdentifier] = true;
            if (!synchronizeBody(world, reference))
                return false;
        }
        foreach (id; world.bodies.keys)
            if (id !in present && !removeBody(world, id))
                return false;

        foreach (id; world.joints.keys)
            if (id !in present && !removeJoint(world, id))
                return false;
        foreach (entity; active)
            if (entity.id() in world.bodies && !synchronizeJoint(world, entity))
                return false;
        return true;
    }

    private bool acquireDefinition(T)(string resource, ref T value)
    {
        if (resource.length == 0)
            return true;
        return readDefinition(engine, resource, value);
    }

    private bool readCollider(ref ColliderComponent collider, out sulfur_physics_shape[] shapes)
    {
        if (collider.resource.length == 0)
        {
            if (collider.shape == PhysicsShape.convexHull || collider.shape == PhysicsShape.triangleMesh)
                return true;
            sulfur_physics_shape shape;
            if (!shapeOf(collider, null, shape))
                return false;
            shapes = [shape];
            return true;
        }
        import bluelava.core.resource_cache : ResourceHandle;
        ResourceHandle resource;
        if (!succeeded(engine.resourceCache().acquireBytes(collider.resource, resource)))
            return false;
        try
        {
            auto data = parseJSON(cast(const(char)[]) resource.bytes());
            if (!readFields(data, collider))
                return false;
            if (auto compound = "shapes" in data.object)
            {
                if (compound.array.length == 0 || compound.array.length > uint.max)
                    return false;
                foreach (ref authored; compound.array)
                {
                    ColliderComponent member;
                    sulfur_physics_shape shape;
                    if (!readFields(authored, member) || !shapeOf(member, &authored, shape))
                        return false;
                    shapes ~= shape;
                }
                return true;
            }
            sulfur_physics_shape shape;
            if (!shapeOf(collider, &data, shape))
                return false;
            shapes = [shape];
            return true;
        }
        catch (Exception error)
        {
            stderr.writeln(sulfurPhysicsModuleIdentifier, ": ", collider.resource, ": ", error.msg);
            return false;
        }
    }

    private bool synchronizeBody(World world, EntityReference entity)
    {
        auto manager = world.domain.components();
        auto definition = *manager.get!RigidBodyComponent(entity);
        version (BlueLavaPhysicsScene)
        {
            if (definition.authoredBody.length != 0)
                return synchronizeAuthoredBody(world, entity, definition);
        }
        else if (definition.authoredBody.length != 0)
            return succeeded(SULFUR_STATUS_UNSUPPORTED);
        auto collider = *manager.get!ColliderComponent(entity);
        PhysicalMaterialComponent material;
        auto materialComponent = manager.get!PhysicalMaterialComponent(entity);
        if (materialComponent !is null)
            material = *materialComponent;
        auto id = entity.entityIdentifier;
        auto current = id in world.bodies;
        if (current !is null && (current.entity != entity || current.definition.authoredBody.length != 0))
        {
            if (!removeBody(world, id))
                return false;
            current = null;
        }
        if (current is null)
        {
            auto sourceShape = collider;
            auto sourceMaterial = material;
            sulfur_physics_shape[] shapes;
            if (!readCollider(sourceShape, shapes) ||
                !acquireDefinition(material.resource, sourceMaterial))
                return false;
            auto nativeDefinition = sulfur_physics_body_defaults(cast(sulfur_physics_motion) definition.motion);
            nativeDefinition.pose = nativePose(PhysicsPose(PhysicsVector(definition.x, definition.y, definition.z),
                definition.rotationX, definition.rotationY, definition.rotationZ, definition.rotationW));
            nativeDefinition.linear_velocity = sulfur_vec3d(definition.velocityX, definition.velocityY, definition.velocityZ);
            nativeDefinition.angular_velocity = sulfur_vec3d(definition.angularX, definition.angularY, definition.angularZ);
            nativeDefinition.mass = definition.mass;
            nativeDefinition.inertia = sulfur_vec3d(definition.inertiaX, definition.inertiaY, definition.inertiaZ);
            nativeDefinition.continuous = definition.continuous;
            nativeDefinition.allow_sleep = definition.allowSleep;
            nativeDefinition.shapes = shapes.ptr;
            nativeDefinition.shape_count = cast(uint) shapes.length;
            nativeDefinition.layers = collider.layers;
            nativeDefinition.mask = collider.mask;
            nativeDefinition.trigger = collider.trigger;
            nativeDefinition.material = sulfur_physics_material(sourceMaterial.friction,
                sourceMaterial.restitution, sourceMaterial.linearDamping, sourceMaterial.angularDamping);
            Body created;
            created.entity = entity;
            created.definition = definition;
            created.collider = collider;
            created.material = material;
            auto status = shapes.length != 0
                ? sulfur_physics_body_add(world.native, &nativeDefinition, &created.native)
                : addSceneBody(world, entity, sourceShape.shape, nativeDefinition, created.native);
            if (!succeeded(status))
                return false;
            world.bodies[id] = created;
            world.entities[created.native] = entity;
            current = id in world.bodies;
        }
        else if (!updateBody(world, *current, definition, collider, material))
            return false;
        version (BlueLavaPhysicsScene)
            return synchronizeScene(world, *current);
        else
            return true;
    }

    private bool updateBody(World world, ref Body body, RigidBodyComponent definition,
        ColliderComponent collider, PhysicalMaterialComponent material)
    {
        auto before = body.definition;
        if (before == definition && body.collider == collider && body.material == material)
            return true;
        if (before.continuous != definition.continuous || before.allowSleep != definition.allowSleep)
            return succeeded(SULFUR_STATUS_UNSUPPORTED);

        if (before.motion == PhysicsMotion.dynamicBody && definition.motion != PhysicsMotion.dynamicBody)
        {
            if (!succeeded(sulfur_physics_body_set_motion(world.native, body.native,
                cast(sulfur_physics_motion) definition.motion)))
                return false;
            body.definition.motion = definition.motion;
        }
        if (body.collider != collider)
        {
            auto source = collider;
            sulfur_physics_shape[] shapes;
            if (!readCollider(source, shapes))
                return false;
            auto oldShape = body.collider;
            oldShape.layers = collider.layers;
            oldShape.mask = collider.mask;
            oldShape.trigger = collider.trigger;
            if (oldShape != collider)
            {
                if (shapes.length == 0)
                    return succeeded(SULFUR_STATUS_UNSUPPORTED);
                if (!succeeded(sulfur_physics_body_set_shapes(world.native, body.native, shapes.ptr,
                    cast(uint) shapes.length)))
                    return false;
            }
            if (!succeeded(sulfur_physics_body_set_collision(world.native, body.native,
                source.layers, source.mask, source.trigger)))
                return false;
            body.collider = collider;
        }
        if (body.definition.motion != definition.motion)
        {
            if (!succeeded(sulfur_physics_body_set_motion(world.native, body.native,
                cast(sulfur_physics_motion) definition.motion)))
                return false;
            body.definition.motion = definition.motion;
        }
        if (before.mass != definition.mass || before.inertiaX != definition.inertiaX ||
            before.inertiaY != definition.inertiaY || before.inertiaZ != definition.inertiaZ)
        {
            if (!succeeded(sulfur_physics_body_set_mass(world.native, body.native, definition.mass,
                sulfur_vec3d(definition.inertiaX, definition.inertiaY, definition.inertiaZ))))
                return false;
            body.definition.mass = definition.mass;
            body.definition.inertiaX = definition.inertiaX;
            body.definition.inertiaY = definition.inertiaY;
            body.definition.inertiaZ = definition.inertiaZ;
        }
        if (body.material != material)
        {
            auto source = material;
            if (!acquireDefinition(material.resource, source) ||
                !succeeded(sulfur_physics_body_set_material(world.native, body.native,
                    sulfur_physics_material(source.friction, source.restitution, source.linearDamping,
                        source.angularDamping))))
                return false;
            body.material = material;
        }
        auto previousPose = PhysicsPose(PhysicsVector(before.x, before.y, before.z), before.rotationX,
            before.rotationY, before.rotationZ, before.rotationW);
        auto updatedPose = PhysicsPose(PhysicsVector(definition.x, definition.y, definition.z), definition.rotationX,
            definition.rotationY, definition.rotationZ, definition.rotationW);
        if (previousPose != updatedPose &&
            !succeeded(sulfur_physics_body_set_pose(world.native, body.native, nativePose(updatedPose))))
            return false;
        body.definition.x = definition.x;
        body.definition.y = definition.y;
        body.definition.z = definition.z;
        body.definition.rotationX = definition.rotationX;
        body.definition.rotationY = definition.rotationY;
        body.definition.rotationZ = definition.rotationZ;
        body.definition.rotationW = definition.rotationW;

        auto linear = sulfur_vec3d(definition.velocityX, definition.velocityY, definition.velocityZ);
        auto angular = sulfur_vec3d(definition.angularX, definition.angularY, definition.angularZ);
        if ((linear != sulfur_vec3d(before.velocityX, before.velocityY, before.velocityZ) ||
            angular != sulfur_vec3d(before.angularX, before.angularY, before.angularZ)) &&
            !succeeded(sulfur_physics_body_set_velocity(world.native, body.native, linear, angular)))
            return false;
        body.definition = definition;
        return true;
    }

    private sulfur_status addSceneBody(World world, EntityReference entity, PhysicsShape shape,
        ref sulfur_physics_body_description description, out sulfur_physics_body body)
    {
        version (BlueLavaPhysicsScene)
        {
            auto provider = engine.modules().capabilityProvider(sceneCapability);
            auto associations = cast(SceneEntityAssociation) provider;
            auto scenes = cast(SulfurSceneAccess) provider;
            SceneInstanceHandle scene;
            SceneNode node;
            if (scenes is null || associations is null || !associations.entityNode(entity, scene, node))
                return SULFUR_STATUS_INVALID_ARGUMENT;
            if (world.bridge is null)
            {
                auto status = sulfur_scene_physics_create(world.native, &world.bridge);
                if (status != SULFUR_STATUS_SUCCESS)
                    return status;
            }
            auto geometry = shape == PhysicsShape.convexHull ? SULFUR_SCENE_PHYSICS_MESH_HULL :
                SULFUR_SCENE_PHYSICS_MESH_TRIANGLES;
            return sulfur_scene_physics_body_add(world.bridge, scenes.nativeInstance(scene), node.value,
                &description, geometry, &body);
        }
        else
            return SULFUR_STATUS_UNSUPPORTED;
    }

    private bool synchronizeJoint(World world, Entity entity)
    {
        auto reference = entity.reference();
        ulong id = reference.entityIdentifier;
        auto component = world.domain.components().get!PhysicsConstraintComponent(reference);
        auto targets = entity.related(physicsConstraintTargetRelationship);
        if (component is null || targets.length == 0)
            return removeJoint(world, id);
        if (targets.length != 1 || targets[0].domainIdentifier != reference.domainIdentifier ||
            targets[0].contextIdentifier != reference.contextIdentifier)
            return false;
        auto other = targets[0].entityIdentifier in world.bodies;
        if (other is null || other.entity != targets[0])
            return removeJoint(world, id);
        auto first = world.bodies[id].native;
        auto second = other.native;
        auto existing = id in world.joints;
        if (existing !is null && existing.first == first && existing.second == second &&
            existing.definition == *component)
            return true;
        if (!removeJoint(world, id))
            return false;
        sulfur_physics_joint_description descriptor;
        descriptor.kind = cast(sulfur_physics_joint_kind) component.kind;
        descriptor.a = first;
        descriptor.b = second;
        descriptor.anchor_a = sulfur_vec3d(component.anchorAX, component.anchorAY, component.anchorAZ);
        descriptor.anchor_b = sulfur_vec3d(component.anchorBX, component.anchorBY, component.anchorBZ);
        descriptor.axis_a = sulfur_vec3d(component.axisAX, component.axisAY, component.axisAZ);
        descriptor.axis_b = sulfur_vec3d(component.axisBX, component.axisBY, component.axisBZ);
        descriptor.distance = component.distance;
        descriptor.stiffness = component.stiffness;
        descriptor.damping = component.damping;
        Joint joint = Joint(0, first, second, *component);
        if (!succeeded(sulfur_physics_joint_add(world.native, &descriptor, &joint.native)))
            return false;
        world.joints[id] = joint;
        return true;
    }

    version (BlueLavaPhysicsScene)
    {
        private bool synchronizeAuthoredBody(World world, EntityReference entity, RigidBodyComponent definition)
        {
            auto provider = engine.modules().capabilityProvider(sceneCapability);
            auto associations = cast(SceneEntityAssociation) provider;
            auto sceneAccess = cast(SulfurSceneAccess) provider;
            if (associations is null || sceneAccess is null)
                return succeeded(SULFUR_STATUS_UNSUPPORTED);
            SceneNode node;
            SceneInstanceHandle scene;
            if (!associations.entityNode(entity, scene, node))
                scene = associations.entityInstance(entity);
            auto id = entity.entityIdentifier;
            auto current = id in world.bodies;
            if (!scene.isValid())
                return removeBody(world, id);
            if (current !is null && current.entity == entity && current.authoredScene == scene &&
                current.definition.authoredBody == definition.authoredBody &&
                current.definition.authoredCollection == definition.authoredCollection)
                return synchronizeScene(world, *current);

            AuthoredBodyImport request;
            request.world = world.native;
            request.collectionName = definition.authoredCollection;
            request.bodyName = definition.authoredBody;
            if (!succeeded(sulfur_physics_world_get_configuration(world.native, &request.config)))
                return false;
            auto visitor = sulfur_scene_document_physics_visitor(&visitCollection, &visitBody, &request);
            sulfur_scene_document_diagnostic diagnostic;
            auto status = sceneAccess.visitDocumentPhysics(scene, visitor, diagnostic);
            if (status != SULFUR_STATUS_SUCCESS || !request.found || !removeBody(world, id))
            {
                if (request.body != 0)
                    cast(void) sulfur_physics_body_remove(world.native, request.body);
                if (status != SULFUR_STATUS_SUCCESS || !request.found)
                {
                    stderr.writeln(sulfurPhysicsModuleIdentifier, ": could not import authored body ",
                        definition.authoredBody, " from collection ", definition.authoredCollection);
                    if (status != SULFUR_STATUS_SUCCESS)
                    {
                        if (diagnostic.subject[0] != 0)
                            stderr.writeln(fromStringz(diagnostic.subject.ptr), ": ", fromStringz(diagnostic.reason.ptr));
                        cast(void) succeeded(status);
                    }
                }
                return false;
            }
            Body created;
            created.entity = entity;
            created.native = request.body;
            created.definition = definition;
            created.definition.motion = cast(PhysicsMotion) request.motion;
            created.authoredScene = scene;
            if (!synchronizeScene(world, created))
            {
                cast(void) sulfur_physics_body_remove(world.native, request.body);
                return false;
            }
            world.bodies[id] = created;
            world.entities[request.body] = entity;
            return true;
        }

        private extern(C) static sulfur_status evaluateDocument(void* user, sulfur_scene_instance* instance,
            double seconds)
        {
            try
            {
                return (cast(SulfurSceneAccess) user).evaluateDocument(instance, seconds);
            }
            catch (Exception)
            {
                return SULFUR_STATUS_INVALID_ARGUMENT;
            }
        }

        private extern(C) static sulfur_event_flow beforeSceneDestroyed(const(void)* payload, void* user)
        {
            auto event = cast(const(SceneInstanceDestroyingEvent)*) payload;
            auto module_ = cast(SulfurPhysicsModule) user;
            foreach (world; module_.worlds)
            {
                if (world.domain.contextId() != event.contextIdentifier)
                    continue;
                foreach (id; world.bodies.keys)
                {
                    auto body = id in world.bodies;
                    if (body.authoredScene == event.instance)
                    {
                        cast(void) module_.removeBody(world, id);
                        continue;
                    }
                    if (body.scene == event.instance)
                    {
                        cast(void) sulfur_scene_physics_unbind(world.bridge, body.native);
                        body.scene = SceneInstanceHandle.init;
                    }
                }
            }
            return SULFUR_EVENT_CONTINUE;
        }

        private bool synchronizeScene(World world, ref Body body)
        {
            auto provider = engine.modules().capabilityProvider(sceneCapability);
            auto associations = cast(SceneEntityAssociation) provider;
            auto sceneAccess = cast(SulfurSceneAccess) provider;
            SceneNode node;
            SceneInstanceHandle scene;
            string authority;
            auto transform = world.domain.components().get!SceneTransformComponent(body.entity);
            if (transform !is null && associations !is null && sceneAccess !is null)
            {
                if (!associations.entityNode(body.entity, scene, node))
                {
                    scene = associations.entityInstance(body.entity);
                    node = SceneNode(uint.max);
                }
                if (transform.authority == physicsAuthority && body.definition.motion != PhysicsMotion.kinematicBody)
                    authority = physicsAuthority;
                else if (body.definition.motion == PhysicsMotion.kinematicBody &&
                    (transform.authority == gameplayAuthority || transform.authority == sceneAuthority))
                    authority = transform.authority;
            }
            if (authority.length == 0)
                scene = SceneInstanceHandle.init;
            if (authority == gameplayAuthority && scene.isValid())
                sceneAccess.applyGameplayTransform(body.entity);
            if (body.scene == scene && (!scene.isValid() || (body.occurrence == node.value && body.authority == authority)))
                return true;
            if (body.scene.isValid() && !succeeded(sulfur_scene_physics_unbind(world.bridge, body.native)))
                return false;
            body.scene = SceneInstanceHandle.init;
            if (!scene.isValid())
                return true;
            if (world.bridge is null && !succeeded(sulfur_scene_physics_create(world.native, &world.bridge)))
                return false;
            auto instance = sceneAccess.nativeInstance(scene);
            if (instance is null)
                return true;
            auto nativeAuthority = authority == physicsAuthority ? SULFUR_SCENE_PHYSICS_BODY_DRIVES_OCCURRENCE :
                SULFUR_SCENE_PHYSICS_OCCURRENCE_DRIVES_KINEMATIC;
            auto status = node.value == uint.max
                ? sulfur_scene_physics_bind_instance(world.bridge, instance, body.native, nativeAuthority)
                : sulfur_scene_physics_bind(world.bridge, instance, node.value, body.native, nativeAuthority);
            if (!succeeded(status))
                return false;
            body.scene = scene;
            body.occurrence = node.value;
            body.authority = authority;
            return true;
        }
    }

    private Body* resolve(EntityReference entity, out World world)
    {
        world = worldFor(entity.domainIdentifier);
        if (world is null || world.domain.contextId() != entity.contextIdentifier)
            return null;
        Entity live;
        if (!world.domain.entities().lookup(entity.entityIdentifier, live) ||
            live.reference() != entity || live.state() != EntityLifecycleState.active ||
            !world.domain.components().has!RigidBodyComponent(entity))
            return null;
        auto body = entity.entityIdentifier in world.bodies;
        return body is null || body.entity != entity ? null : body;
    }

    PhysicsStatus state(EntityReference entity, out PhysicsState result)
    {
        World world;
        auto body = resolve(entity, world);
        if (body is null)
            return PhysicsStatus.notFound;
        sulfur_physics_body_state state;
        auto status = sulfur_physics_body_get(world.native, body.native, &state);
        if (status == SULFUR_STATUS_SUCCESS)
            result = PhysicsState(cast(PhysicsMotion) state.motion, pose(state.pose),
                vector(state.linear_velocity), vector(state.angular_velocity),
                vector(state.linear_acceleration), vector(state.angular_acceleration), state.sleeping);
        return statusOf(status);
    }

    PhysicsStatus setPose(EntityReference entity, PhysicsPose pose)
    {
        World world;
        auto body = resolve(entity, world);
        return body is null ? PhysicsStatus.notFound :
            statusOf(sulfur_physics_body_set_pose(world.native, body.native, nativePose(pose)));
    }

    PhysicsStatus restoreState(EntityReference entity, PhysicsState state)
    {
        World world;
        auto body = resolve(entity, world);
        if (body is null)
            return PhysicsStatus.notFound;
        if (body.definition.motion != state.motion)
            return PhysicsStatus.invalid;
        auto status = sulfur_physics_body_set_pose(world.native, body.native, nativePose(state.pose));
        if (status == SULFUR_STATUS_SUCCESS && state.motion != PhysicsMotion.staticBody)
            status = sulfur_physics_body_set_velocity(world.native, body.native, nativeVector(state.velocity),
                nativeVector(state.angularVelocity));
        if (status == SULFUR_STATUS_SUCCESS && state.motion == PhysicsMotion.dynamicBody && state.sleeping)
            status = sulfur_physics_body_set_sleeping(world.native, body.native, true);
        return statusOf(status);
    }

    PhysicsStatus setVelocity(EntityReference entity, PhysicsVector linear, PhysicsVector angular)
    {
        World world;
        auto body = resolve(entity, world);
        return body is null ? PhysicsStatus.notFound : statusOf(sulfur_physics_body_set_velocity(
            world.native, body.native, nativeVector(linear), nativeVector(angular)));
    }

    PhysicsStatus setSleeping(EntityReference entity, bool sleeping)
    {
        World world;
        auto body = resolve(entity, world);
        return body is null ? PhysicsStatus.notFound : statusOf(sulfur_physics_body_set_sleeping(
            world.native, body.native, sleeping));
    }

    PhysicsStatus setKinematicTarget(EntityReference entity, PhysicsPose target, double duration)
    {
        World world;
        auto body = resolve(entity, world);
        if (body is null)
            return PhysicsStatus.notFound;
        version (BlueLavaPhysicsScene)
            if (body.scene.isValid() && body.authority != physicsAuthority)
                return PhysicsStatus.invalid;
        return statusOf(sulfur_physics_body_set_kinematic_target(world.native, body.native, nativePose(target),
            duration / world.secondsPerUnit));
    }

    PhysicsStatus applyForce(EntityReference entity, PhysicsVector force, PhysicsVector point)
    {
        World world;
        auto body = resolve(entity, world);
        return body is null ? PhysicsStatus.notFound : statusOf(sulfur_physics_body_add_force(
            world.native, body.native, nativeVector(force), nativeVector(point)));
    }

    PhysicsStatus applyImpulse(EntityReference entity, PhysicsVector impulse, PhysicsVector point)
    {
        World world;
        auto body = resolve(entity, world);
        return body is null ? PhysicsStatus.notFound : statusOf(sulfur_physics_body_add_impulse(
            world.native, body.native, nativeVector(impulse), nativeVector(point)));
    }

    PhysicsStatus applyTorque(EntityReference entity, PhysicsVector torque)
    {
        World world;
        auto body = resolve(entity, world);
        return body is null ? PhysicsStatus.notFound : statusOf(sulfur_physics_body_add_torque(
            world.native, body.native, nativeVector(torque)));
    }

    PhysicsStatus applyAngularImpulse(EntityReference entity, PhysicsVector impulse)
    {
        World world;
        auto body = resolve(entity, world);
        return body is null ? PhysicsStatus.notFound : statusOf(sulfur_physics_body_add_angular_impulse(
            world.native, body.native, nativeVector(impulse)));
    }

    PhysicsStatus setGravity(ulong domain, PhysicsVector gravity)
    {
        auto world = worldFor(domain);
        return world is null ? PhysicsStatus.notFound :
            statusOf(sulfur_physics_world_set_gravity(world.native, nativeVector(gravity)));
    }

    private bool queryFilter(World world, PhysicsQuery query, out sulfur_physics_query_filter filter)
    {
        filter = sulfur_physics_query_filter(query.layers, query.mask, 0, query.includeTriggers);
        if (!query.ignore.isValid())
            return true;
        World owning;
        auto ignore = resolve(query.ignore, owning);
        if (ignore is null || owning !is world)
            return false;
        filter.ignore = ignore.native;
        return true;
    }

    PhysicsStatus raycast(ulong domain, PhysicsVector origin, PhysicsVector displacement,
        PhysicsQuery query, out PhysicsHit result)
    {
        auto world = worldFor(domain);
        if (world is null)
            return PhysicsStatus.notFound;
        sulfur_physics_query_filter filter;
        if (!queryFilter(world, query, filter))
            return PhysicsStatus.invalid;
        sulfur_physics_hit hit;
        auto status = sulfur_physics_world_raycast(world.native, nativeVector(origin), nativeVector(displacement), &filter, &hit);
        if (status != SULFUR_STATUS_SUCCESS)
            return statusOf(status);
        auto entity = hit.body in world.entities;
        if (entity !is null)
            result = PhysicsHit(*entity, hit.shape, vector(hit.point), vector(hit.normal), hit.fraction);
        return PhysicsStatus.success;
    }

    PhysicsStatus overlap(ulong domain, ColliderComponent collider, PhysicsPose position,
        PhysicsQuery query, out EntityReference[] entities)
    {
        auto world = worldFor(domain);
        if (world is null)
            return PhysicsStatus.notFound;
        sulfur_physics_query_filter filter;
        sulfur_physics_shape[] shapes;
        if (!queryFilter(world, query, filter) || !readCollider(collider, shapes) || shapes.length == 0)
            return PhysicsStatus.invalid;
        auto hits = new sulfur_physics_body[world.bodies.length];
        bool[sulfur_physics_body] seen;
        EntityReference[] matches;
        foreach (ref shape; shapes)
        {
            size_t count;
            auto status = sulfur_physics_world_overlap(world.native, &shape, nativePose(position), &filter,
                hits.ptr, hits.length, &count);
            if (status != SULFUR_STATUS_SUCCESS)
                return statusOf(status);
            foreach (hit; hits[0 .. count])
            {
                if (hit in seen)
                    continue;
                if (auto entity = hit in world.entities)
                {
                    seen[hit] = true;
                    matches ~= *entity;
                }
            }
        }
        entities = matches;
        return PhysicsStatus.success;
    }

    PhysicsStatus sweep(ulong domain, ColliderComponent collider, PhysicsPose position, PhysicsVector displacement,
        PhysicsQuery query, out PhysicsHit result)
    {
        auto world = worldFor(domain);
        if (world is null)
            return PhysicsStatus.notFound;
        sulfur_physics_query_filter filter;
        sulfur_physics_shape[] shapes;
        if (!queryFilter(world, query, filter) || !readCollider(collider, shapes) || shapes.length == 0)
            return PhysicsStatus.invalid;
        PhysicsHit nearest;
        foreach (ref shape; shapes)
        {
            sulfur_physics_hit hit;
            auto status = sulfur_physics_world_sweep(world.native, &shape, nativePose(position),
                nativeVector(displacement), &filter, &hit);
            if (status != SULFUR_STATUS_SUCCESS)
                return statusOf(status);
            if (auto entity = hit.body in world.entities)
                if (!nearest.entity.isValid() || hit.fraction < nearest.fraction)
                    nearest = PhysicsHit(*entity, hit.shape, vector(hit.point), vector(hit.normal), hit.fraction);
        }
        result = nearest;
        return PhysicsStatus.success;
    }

    // --- ComponentSettings ---

    override bool usesComponent(string typeIdentifier)
    {
        foreach (T; AliasTypes)
            if (typeIdentifier == componentIdentifierOf!T)
                return true;
        return false;
    }

    override string takeComponents(EntityReference entity)
    {
        auto world = worldFor(entity.domainIdentifier);
        Entity live;
        if (world is null || world.domain.contextId() != entity.contextIdentifier ||
            !world.domain.entities().lookup(entity.entityIdentifier, live) || live.reference() != entity)
            return "The entity is not in a physics world.";
        auto components = world.domain.components();
        auto definition = components.get!RigidBodyComponent(entity);
        // The next update skips these as well.
        if (live.state() != EntityLifecycleState.active || definition is null ||
            (definition.authoredBody.length == 0 && !components.has!ColliderComponent(entity)))
            return null;
        if (!synchronizeBody(world, entity))
            return "Physics cannot use this value for a live body.";
        if (entity.entityIdentifier in world.bodies && !synchronizeJoint(world, live))
            return "Physics cannot use this value for the constraint.";
        return null;
    }

    // --- PersistenceParticipant ---

    override string participantIdentifier() const { return sulfurPhysicsModuleIdentifier; }
    override uint persistenceSchemaVersion() const { return 1; }
    override PersistenceRestoreStage restoreStage() const { return PersistenceRestoreStage.systemsAndCapabilities; }
    override string[] applicableScopes() const { return null; }
    override string[] restoreDependencies() const { return [coreRelationshipsParticipantId, "bluelava.scene.sulfur"]; }

    override PersistenceStatus captureState(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string error)
    {
        import std.conv : to;
        error = null;
        foreach (world; worlds.byValue)
        {
            if (world is null || world.domain is null || world.native is null) continue;
            string domName = world.domain.identifier();
            if (!context.permitsDomain(domName)) continue;

            sulfur_physics_world_configuration cfg;
            if (sulfur_physics_world_get_configuration(world.native, &cfg) == SULFUR_STATUS_SUCCESS)
            {
                entries ~= PersistenceEntry(participantIdentifier(), "physics_world:" ~ domName,
                    persistenceSchemaVersion(), false, propMap([
                        PropertyMapEntry("domain", propString(domName)),
                        PropertyMapEntry("gravityX", propFloat(cfg.gravity.x)),
                        PropertyMapEntry("gravityY", propFloat(cfg.gravity.y)),
                        PropertyMapEntry("gravityZ", propFloat(cfg.gravity.z)),
                        PropertyMapEntry("rightAxis", propInt(cfg.axes[0])),
                        PropertyMapEntry("upAxis", propInt(cfg.axes[1])),
                        PropertyMapEntry("frontAxis", propInt(cfg.axes[2])),
                    ]));
            }

            foreach (eid, ref b; world.bodies)
            {
                Entity ent;
                if (!world.domain.entities().lookup(eid, ent)) continue;
                if (!context.permitsEntity(ent)) continue;
                PhysicsState ps;
                if (state(b.entity, ps) != PhysicsStatus.success) continue;
                entries ~= PersistenceEntry(participantIdentifier(),
                    "physics_body:" ~ domName ~ ":" ~ eid.to!string,
                    persistenceSchemaVersion(), false, propMap([
                        PropertyMapEntry("domain", propString(domName)),
                        PropertyMapEntry("entityId", propUint(eid)),
                        PropertyMapEntry("motion", propInt(cast(long) ps.motion)),
                        PropertyMapEntry("x", propFloat(ps.pose.position.x)),
                        PropertyMapEntry("y", propFloat(ps.pose.position.y)),
                        PropertyMapEntry("z", propFloat(ps.pose.position.z)),
                        PropertyMapEntry("rx", propFloat(ps.pose.rotationX)),
                        PropertyMapEntry("ry", propFloat(ps.pose.rotationY)),
                        PropertyMapEntry("rz", propFloat(ps.pose.rotationZ)),
                        PropertyMapEntry("rw", propFloat(ps.pose.rotationW)),
                        PropertyMapEntry("vx", propFloat(ps.velocity.x)),
                        PropertyMapEntry("vy", propFloat(ps.velocity.y)),
                        PropertyMapEntry("vz", propFloat(ps.velocity.z)),
                        PropertyMapEntry("ax", propFloat(ps.angularVelocity.x)),
                        PropertyMapEntry("ay", propFloat(ps.angularVelocity.y)),
                        PropertyMapEntry("az", propFloat(ps.angularVelocity.z)),
                        PropertyMapEntry("sleeping", propBool(ps.sleeping)),
                    ]));
            }
        }
        return PersistenceStatus.success;
    }

    override PersistenceStatus captureIncremental(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string[] deletedKeys, out string error)
    {
        deletedKeys = null;
        return captureState(context, entries, error);
    }

    override PersistenceStatus validateState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        foreach (ref entry; entries)
        {
            if (entry.deleted) continue;
            if (entry.payload.kind != PropertyValueKind.map ||
                propMapString(entry.payload, "domain").length == 0)
            {
                error = "Malformed physics persistence entry '" ~ entry.recordKey ~ "'";
                return PersistenceStatus.corruptedData;
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus restoreState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        pendingGravityRestore.clear();
        pendingAxesRestore.clear();
        pendingBodyRestores = null;

        foreach (ref entry; entries)
        {
            if (entry.deleted) continue;
            string domName = propMapString(entry.payload, "domain");
            if (entry.recordKey.length > 14 && entry.recordKey[0 .. 14] == "physics_world:")
            {
                pendingGravityRestore[domName] = PhysicsVector(
                    propMapFloat(entry.payload, "gravityX", 0.0),
                    propMapFloat(entry.payload, "gravityY", -9.81),
                    propMapFloat(entry.payload, "gravityZ", 0.0));
                int[3] axes = [cast(int) propMapInt(entry.payload, "rightAxis", 0),
                    cast(int) propMapInt(entry.payload, "upAxis", 0),
                    cast(int) propMapInt(entry.payload, "frontAxis", 0)];
                if (axes[0] != 0 && axes[1] != 0 && axes[2] != 0)
                    pendingAxesRestore[domName] = axes;
            }
            else if (entry.recordKey.length > 13 && entry.recordKey[0 .. 13] == "physics_body:")
            {
                ulong eid = propMapUint(entry.payload, "entityId", 0);
                if (eid == 0) continue;
                PhysicsState ps;
                ps.motion = cast(PhysicsMotion) propMapInt(entry.payload, "motion", 0);
                ps.pose = PhysicsPose(
                    PhysicsVector(
                        propMapFloat(entry.payload, "x", 0.0),
                        propMapFloat(entry.payload, "y", 0.0),
                        propMapFloat(entry.payload, "z", 0.0)),
                    propMapFloat(entry.payload, "rx", 0.0),
                    propMapFloat(entry.payload, "ry", 0.0),
                    propMapFloat(entry.payload, "rz", 0.0),
                    propMapFloat(entry.payload, "rw", 1.0));
                ps.velocity = PhysicsVector(
                    propMapFloat(entry.payload, "vx", 0.0),
                    propMapFloat(entry.payload, "vy", 0.0),
                    propMapFloat(entry.payload, "vz", 0.0));
                ps.angularVelocity = PhysicsVector(
                    propMapFloat(entry.payload, "ax", 0.0),
                    propMapFloat(entry.payload, "ay", 0.0),
                    propMapFloat(entry.payload, "az", 0.0));
                ps.sleeping = propMapBool(entry.payload, "sleeping", false);
                pendingBodyRestores ~= PendingBodyRestore(domName, eid, ps);
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus reconstructTransient(ref PersistenceRestoreContext context,
        out string error)
    {
        version (BlueLavaPhysicsScene)
        {
            foreach (domName, axes; pendingAxesRestore)
            {
                Domain dom;
                World world = engine.domains().lookup(domName, dom) ? worldFor(dom.id()) : null;
                if (world !is null && !restoreAxes(world, axes))
                {
                    pendingAxesRestore.clear();
                    error = "unable to restore the physics axes of domain '" ~ domName ~ "'";
                    return PersistenceStatus.restoreFailed;
                }
            }
        }
        pendingAxesRestore.clear();
        foreach (world; worlds.byValue)
        {
            if (world !is null && world.native !is null)
            {
                cast(void) synchronize(world);
            }
        }
        foreach (domName, grav; pendingGravityRestore)
        {
            Domain dom;
            if (engine.domains().lookup(domName, dom))
            {
                cast(void) setGravity(dom.id(), grav);
            }
        }
        foreach (ref item; pendingBodyRestores)
        {
            EntityReference liveRef;
            if (!context.resolveEntityReference(PersistentEntityId(item.domainName, item.entityId), liveRef))
            {
                continue;
            }
            if (auto w = worldFor(liveRef.domainIdentifier))
            {
                cast(void) synchronize(w);
            }
            cast(void) restoreState(liveRef, item.state);
            if (!item.state.sleeping && item.state.motion == PhysicsMotion.dynamicBody)
            {
                cast(void) setSleeping(liveRef, false);
            }
        }
        pendingGravityRestore.clear();
        pendingBodyRestores = null;
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus migrateState(uint fromVersion, uint toVersion,
        ref PersistenceEntry[] entries, out string error)
    {
        error = null;
        return fromVersion == toVersion ? PersistenceStatus.success : PersistenceStatus.migrationFailed;
    }

    override void releasePersistenceResources()
    {
        pendingGravityRestore.clear();
        pendingAxesRestore.clear();
        pendingBodyRestores = null;
    }
}

private bool readDefinition(T)(EngineContext engine, string resource, ref T value)
{
    import bluelava.core.resource_cache : ResourceHandle;
    ResourceHandle handle;
    if (!succeeded(engine.resourceCache().acquireBytes(resource, handle)))
        return false;
    try
    {
        return readFields(parseJSON(cast(const(char)[]) handle.bytes()), value);
    }
    catch (Exception error)
    {
        stderr.writeln(sulfurPhysicsModuleIdentifier, ": ", resource, ": ", error.msg);
        return false;
    }
}

private double number(const ref JSONValue value)
{
    return value.type == JSONType.integer ? cast(double) value.integer : value.floating;
}

private bool readFields(T)(const JSONValue data, ref T value)
{
    import std.traits : FieldNameTuple;

    foreach (field; FieldNameTuple!T)
    {
        static if (field != "resource")
        {
            auto fieldValue = field in data.object;
            if (fieldValue is null)
                continue;
            alias Field = typeof(__traits(getMember, value, field));
            static if (is(Field == enum))
            {
                auto index = fieldValue.integer;
                if (index < Field.min || index > Field.max)
                    return false;
                __traits(getMember, value, field) = cast(Field) index;
            }
            else static if (is(Field == double))
                __traits(getMember, value, field) = number(*fieldValue);
            else static if (is(Field == bool))
                __traits(getMember, value, field) = fieldValue.boolean;
            else static if (is(Field == ulong))
                __traits(getMember, value, field) = fieldValue.uinteger;
        }
    }
    return true;
}
