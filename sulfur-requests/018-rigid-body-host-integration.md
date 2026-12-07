# Sulfur request 018 — Rigid-body host integration

Blue Lava consumes the public rigid-body API and the generic scene bridge in
`//modules/physics:physics_sulfur` and `//modules/physics:physics_sulfur_scene`.

- **Live body configuration.** Expose checked body property and collider
  mutation using an existing body ID. Hosts need to change motion, mass and
  inertia, material, filters and triggers, and replace shapes without replacing
  body identity, constraints, velocities and subscriptions. A body-property or
  collider update descriptor and an atomic update operation would provide this
  contract. Blue Lava can perform operations on live poses and velocities
  today. Component definition changes require replacing the affected body.
- **World time units.** Expose a seconds-based step entry point that honors a
  world's `seconds_per_unit` while keeping input and resulting state in world
  units. The current implementation validates and stores the unit metadata but
  steps with the supplied numeric delta. This blocks using a non-second world
  time unit directly with Blue Lava's authoritative domain clock.
- **Instance placement binding.** Let `sulfur_scene_physics_bind` target an
  instance placement as well as an occurrence, with the same authority and
  unit conversion rules. Blue Lava can bind placed or mounted occurrences
  today. An entity that owns a whole instance needs an unambiguous instance
  placement target.
- **Kinematic document evaluation.** Expose a bridge hook or adapter for
  evaluating a scene document at the caller's simulation timestamp before
  sampling an occurrence. The current pull evaluates the native scene
  instance, which cannot independently advance a document runtime's animation
  state. Frame-independent document animation as a kinematic driver depends on
  this contract.

- **Presented scene coordinates.** Allow the bridge to accept the convention
  of an evaluated instance. The current bridge reads asset-authored axes and
  units, so applying that conversion after the host has transformed the
  instance root can use the wrong basis. Blue Lava currently binds physics
  only for occurrences presented in the scene's authored convention.
