// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.physics.api;

import bluelava.core.entity_model : EntityReference;
import bluelava.core.types : Component, Editable;

enum physicsCapability = "bluelava.physics";

enum PhysicsStatus { success, notFound, invalid, unavailable, failed }
enum PhysicsMotion { staticBody, dynamicBody, kinematicBody }
enum PhysicsShape { sphere, circle, box, capsule, plane, convexHull, triangleMesh }
enum PhysicsJoint { distance, spring, fixed, hinge, slider }
enum PhysicsPhase { begin, persist, end }
enum PhysicsEventKind { collision, contact, trigger }

struct PhysicsVector
{
    double x = 0, y = 0, z = 0;
}

struct PhysicsPose
{
    PhysicsVector position;
    double rotationX = 0, rotationY = 0, rotationZ = 0, rotationW = 1;
}

@Component("bluelava.physics.body")
struct RigidBodyComponent
{
    @Editable PhysicsMotion motion = PhysicsMotion.dynamicBody;
    @Editable double mass = 1;
    @Editable double inertiaX = 0, inertiaY = 0, inertiaZ = 0;
    @Editable double x = 0, y = 0, z = 0;
    @Editable double rotationX = 0, rotationY = 0, rotationZ = 0, rotationW = 1;
    @Editable double velocityX = 0, velocityY = 0, velocityZ = 0;
    @Editable double angularX = 0, angularY = 0, angularZ = 0;
    @Editable bool continuous = false;
    @Editable bool allowSleep = true;
    @Editable string authoredBody;
    @Editable string authoredCollection;
}

@Component("bluelava.physics.collider")
struct ColliderComponent
{
    @Editable PhysicsShape shape;
    @Editable double radius = 0.5;
    @Editable double halfX = 0.5, halfY = 0.5, halfZ = 0.5;
    @Editable double normalX = 0, normalY = 1, normalZ = 0, planeOffset = 0;
    @Editable double x = 0, y = 0, z = 0;
    @Editable double rotationX = 0, rotationY = 0, rotationZ = 0, rotationW = 1;
    @Editable ulong layers = ulong.max, mask = ulong.max;
    @Editable bool trigger = false;
    @Editable string resource;
}

@Component("bluelava.physics.material")
struct PhysicalMaterialComponent
{
    @Editable double friction = 0.5, restitution = 0;
    @Editable double linearDamping = 0, angularDamping = 0;
    @Editable string resource;
}

enum physicsConstraintTargetRelationship = "bluelava.physics.constraint-target";

@Component("bluelava.physics.constraint")
struct PhysicsConstraintComponent
{
    @Editable PhysicsJoint kind;
    @Editable double anchorAX = 0, anchorAY = 0, anchorAZ = 0;
    @Editable double anchorBX = 0, anchorBY = 0, anchorBZ = 0;
    @Editable double axisAX = 1, axisAY = 0, axisAZ = 0;
    @Editable double axisBX = 1, axisBY = 0, axisBZ = 0;
    @Editable double distance = 0, stiffness = 0, damping = 0;
}

struct PhysicsState
{
    PhysicsMotion motion;
    PhysicsPose pose;
    PhysicsVector velocity, angularVelocity, acceleration, angularAcceleration;
    bool sleeping;
}

struct PhysicsQuery
{
    ulong layers = ulong.max, mask = ulong.max;
    EntityReference ignore;
    bool includeTriggers;
}

struct PhysicsHit
{
    EntityReference entity;
    uint shape;
    PhysicsVector point, normal;
    double fraction = 0;
}

struct PhysicsContact
{
    PhysicsVector point, normal;
    double penetration = 0, normalImpulse = 0;
    uint shapeA, shapeB;
}

struct PhysicsEvent
{
    ulong contextIdentifier, domainIdentifier;
    ulong entityA, entityB;
    uint generationA, generationB;
    PhysicsEventKind kind;
    PhysicsPhase phase;
    double time = 0;
    uint contactCount;
    PhysicsContact[4] contacts;
}

interface PhysicsCapability
{
    PhysicsStatus state(EntityReference entity, out PhysicsState result);
    PhysicsStatus restoreState(EntityReference entity, PhysicsState state);
    PhysicsStatus setPose(EntityReference entity, PhysicsPose pose);
    PhysicsStatus setVelocity(EntityReference entity, PhysicsVector linear, PhysicsVector angular);
    PhysicsStatus setSleeping(EntityReference entity, bool sleeping);
    PhysicsStatus setKinematicTarget(EntityReference entity, PhysicsPose target, double duration);
    PhysicsStatus applyForce(EntityReference entity, PhysicsVector force, PhysicsVector point);
    PhysicsStatus applyImpulse(EntityReference entity, PhysicsVector impulse, PhysicsVector point);
    PhysicsStatus applyTorque(EntityReference entity, PhysicsVector torque);
    PhysicsStatus applyAngularImpulse(EntityReference entity, PhysicsVector impulse);
    PhysicsStatus setGravity(ulong domain, PhysicsVector gravity);
    PhysicsStatus raycast(ulong domain, PhysicsVector origin, PhysicsVector displacement,
        PhysicsQuery query, out PhysicsHit hit);
    PhysicsStatus overlap(ulong domain, ColliderComponent shape, PhysicsPose pose,
        PhysicsQuery query, out EntityReference[] entities);
    PhysicsStatus sweep(ulong domain, ColliderComponent shape, PhysicsPose pose, PhysicsVector displacement,
        PhysicsQuery query, out PhysicsHit hit);
}
