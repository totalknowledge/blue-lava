// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.physics.sulfur_provider;

import bluelava.core.scripting : ScriptBindingProvider, ScriptBindings, ScriptingConfig;
import bluelava.modules.physics.script : ScriptPhysicsApi, physicsScriptEvents;
import bluelava.core.context : EngineContext;
import bluelava.core.component_pool : ComponentLifecycleEvent, ComponentLifecycleEventKind, componentLifecycleEventType;
import bluelava.core.domain : Domain;
import bluelava.core.entity_model : Entity, EntityReference, EntityLifecycleState,
    EntityLifecycleEvent, EntityLifecycleEventKind, entityLifecycleEventType;
import bluelava.core.module_descriptors;
import bluelava.core.types : PropertyValue, PropertyValueKind, TypeRegistrationStatus, componentIdentifierOf;
import bluelava.modules.physics.api;
public import bluelava.modules.physics.events;
import bluelava.sulfur.native;
import std.json : JSONType, parseJSON;
import std.stdio : stderr;
import std.string : fromStringz;

version (BlueLavaPhysicsScene)
{
    import bluelava.modules.scene.api : SceneInstanceHandle, SceneNode, sceneCapability;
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

private bool shapeOf(ColliderComponent collider, out sulfur_physics_shape native)
{
    native.local = nativePose(PhysicsPose.init);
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
    Body[ulong] bodies;
    EntityReference[sulfur_physics_body] entities;
    Joint[ulong] joints;
    sulfur_status eventStatus;
    version (BlueLavaPhysicsScene)
        sulfur_scene_physics* bridge;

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
        auto status = engine.enqueueEvent(type, &event);
        if (eventStatus == SULFUR_STATUS_SUCCESS)
            eventStatus = status;
    }
}

private extern(C) sulfur_event_flow forwardEvent(PhysicsEventKind kind)(const(void)* payload, void* user)
{
    (cast(World) user).publish(kind, *cast(const(sulfur_physics_event)*) payload);
    return SULFUR_EVENT_CONTINUE;
}

private final class SulfurPhysicsModule : EngineModule, ScriptBindingProvider, ModuleLifecycle, DomainModule, PhysicsCapability
{
    private EngineContext engine;
    private sulfur_physics_context* native;
    private World[ulong] worlds;
    private sulfur_event_subscription entitySubscription, componentSubscription;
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
                    event.entityIdentifier, event.entityGeneration);
        }
        return SULFUR_EVENT_CONTINUE;
    }

    private void detachEntity(ulong context, ulong domain, ulong id, uint generation)
    {
        auto world = worldFor(domain);
        if (world is null || world.domain.contextId() != context)
            return;
        auto body = id in world.bodies;
        if (body !is null && body.entity.generation == generation)
            cast(void) removeBody(world, id);
    }

    private bool setting(Domain domain, string name, out PropertyValue value)
    {
        string key = physicsCapability ~ ".";
        return engine.configuration().get(key ~ domain.identifier() ~ "." ~ name, value) ||
            engine.configuration().get(key ~ name, value);
    }

    private bool configure(Domain domain, out sulfur_physics_world_config config)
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
        foreach (i, name; ["rightAxis", "upAxis", "frontAxis"])
        {
            if (!setting(domain, name, option))
                continue;
            if (option.kind != PropertyValueKind.signedInteger ||
                option.signedValue < -3 || option.signedValue > 3)
                return false;
            config.axes[i] = cast(int) option.signedValue;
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
        return config.seconds_per_unit == 1;
    }

    bool initializeDomain(void* handle)
    {
        auto domain = cast(Domain) handle;
        auto world = new World;
        world.domain = domain;
        world.engine = engine;
        sulfur_physics_world_config config;
        if (!configure(domain, config))
        {
            stderr.writeln(sulfurPhysicsModuleIdentifier, ": invalid configuration for ", domain.identifier());
            return false;
        }
        if (!succeeded(sulfur_physics_world_create(native, &config, &world.native)))
            return false;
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
            return false;
        }
        worlds[domain.id()] = world;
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
        auto world = worldFor(domain.id());
        if (!synchronize(world))
            return false;
        if (delta == 0)
            return true;
        double seconds = delta / 1_000_000_000.0;
        version (BlueLavaPhysicsScene)
        {
            if (world.bridge !is null && !succeeded(sulfur_scene_physics_pull(world.bridge,
                domain.elapsedSimulationNanoseconds() / 1_000_000_000.0, seconds)))
                return false;
        }
        world.eventStatus = SULFUR_STATUS_SUCCESS;
        if (!succeeded(sulfur_physics_world_step(world.native, seconds, null)) ||
            !succeeded(world.eventStatus))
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
        auto active = components.queryEntities([componentIdentifierOf!RigidBodyComponent,
            componentIdentifierOf!ColliderComponent]);
        bool[ulong] present;
        foreach (entity; active)
        {
            auto reference = entity.reference();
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
            if (!synchronizeJoint(world, entity))
                return false;
        return true;
    }

    private bool acquireDefinition(T)(string resource, ref T value)
    {
        if (resource.length == 0)
            return true;
        return readDefinition(engine, resource, value);
    }

    private bool synchronizeBody(World world, EntityReference entity)
    {
        auto manager = world.domain.components();
        auto definition = *manager.get!RigidBodyComponent(entity);
        auto collider = *manager.get!ColliderComponent(entity);
        PhysicalMaterialComponent material;
        auto materialComponent = manager.get!PhysicalMaterialComponent(entity);
        if (materialComponent !is null)
            material = *materialComponent;
        auto id = entity.entityIdentifier;
        auto current = id in world.bodies;
        if (current !is null && (current.entity != entity || current.definition != definition ||
            current.collider != collider || current.material != material))
        {
            if (!removeBody(world, id))
                return false;
            current = null;
        }
        if (current is null)
        {
            auto sourceShape = collider;
            auto sourceMaterial = material;
            if (!acquireDefinition(collider.resource, sourceShape) ||
                !acquireDefinition(material.resource, sourceMaterial))
                return false;
            sulfur_physics_shape shape;
            if (!shapeOf(sourceShape, shape))
                return false;
            auto nativeDefinition = sulfur_physics_body_defaults(cast(sulfur_physics_motion) definition.motion);
            nativeDefinition.pose = nativePose(PhysicsPose(PhysicsVector(definition.x, definition.y, definition.z),
                definition.rotationX, definition.rotationY, definition.rotationZ, definition.rotationW));
            nativeDefinition.linear_velocity = sulfur_vec3d(definition.velocityX, definition.velocityY, definition.velocityZ);
            nativeDefinition.angular_velocity = sulfur_vec3d(definition.angularX, definition.angularY, definition.angularZ);
            nativeDefinition.mass = definition.mass;
            nativeDefinition.continuous = definition.continuous;
            nativeDefinition.allow_sleep = definition.allowSleep;
            nativeDefinition.shapes = &shape;
            nativeDefinition.shape_count = 1;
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
            if (!succeeded(sulfur_physics_body_add(world.native, &nativeDefinition, &created.native)))
                return false;
            world.bodies[id] = created;
            world.entities[created.native] = entity;
            current = id in world.bodies;
        }
        version (BlueLavaPhysicsScene)
            return synchronizeScene(world, *current);
        else
            return true;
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
        sulfur_physics_joint_desc descriptor;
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
        private extern(C) static sulfur_event_flow beforeSceneDestroyed(const(void)* payload, void* user)
        {
            auto event = cast(const(SceneInstanceDestroyingEvent)*) payload;
            auto module_ = cast(SulfurPhysicsModule) user;
            foreach (world; module_.worlds)
            {
                if (world.domain.contextId() != event.contextIdentifier)
                    continue;
                foreach (ref body; world.bodies)
                    if (body.scene == event.instance)
                    {
                        cast(void) sulfur_scene_physics_unbind(world.bridge, body.native);
                        body.scene = SceneInstanceHandle.init;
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
            if (transform !is null && associations !is null && sceneAccess !is null &&
                associations.entityNode(body.entity, scene, node))
            {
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
            if (!sceneAccess.usesAuthoredConvention(scene))
            {
                stderr.writeln(sulfurPhysicsModuleIdentifier, ": scene physics requires the authored scene convention");
                return false;
            }
            if (!succeeded(sulfur_scene_physics_bind(world.bridge, instance, node.value,
                body.native, authority == physicsAuthority ? SULFUR_SCENE_PHYSICS_BODY_DRIVES_OCCURRENCE :
                    SULFUR_SCENE_PHYSICS_OCCURRENCE_DRIVES_KINEMATIC)))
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
            !world.domain.components().has!RigidBodyComponent(entity) ||
            !world.domain.components().has!ColliderComponent(entity))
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
        return statusOf(sulfur_physics_body_set_kinematic_target(world.native, body.native, nativePose(target), duration));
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
        sulfur_physics_shape shape;
        if (!queryFilter(world, query, filter) || !acquireDefinition(collider.resource, collider) ||
            !shapeOf(collider, shape))
            return PhysicsStatus.invalid;
        auto hits = new sulfur_physics_body[world.bodies.length];
        size_t count;
        auto status = sulfur_physics_world_overlap(world.native, &shape, nativePose(position), &filter,
            hits.ptr, hits.length, &count);
        if (status != SULFUR_STATUS_SUCCESS)
            return statusOf(status);
        foreach (hit; hits[0 .. count])
            if (auto entity = hit in world.entities)
                entities ~= *entity;
        return PhysicsStatus.success;
    }
}

private bool readDefinition(T)(EngineContext engine, string resource, ref T value)
{
    import bluelava.core.resource_cache : ResourceHandle;
    import std.traits : FieldNameTuple;
    ResourceHandle handle;
    if (!succeeded(engine.resourceCache().acquireBytes(resource, handle)))
        return false;
    try
    {
        auto data = parseJSON(cast(const(char)[]) handle.bytes());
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
                    __traits(getMember, value, field) = fieldValue.type == JSONType.integer
                        ? cast(double) fieldValue.integer : fieldValue.floating;
            }
        }
        return true;
    }
    catch (Exception error)
    {
        stderr.writeln(sulfurPhysicsModuleIdentifier, ": ", resource, ": ", error.msg);
        return false;
    }
}
