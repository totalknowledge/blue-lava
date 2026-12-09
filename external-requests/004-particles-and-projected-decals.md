# 004. GPU particle emitters and projected decals

## Status

- **Particle emitters: delivered.** Sulfur `e8d7436` ("Particles") adds the `sulfur_scene_particle_emitter_*` API to `<sulfur/scene.h>`, along with Scene renderer drawing. Sulfur then added emitter pause and resume, linear and angular damping, multi-point lifetime curves for size, color, velocity and angular velocity, rotation and damping variation, time scale, start bursts, warmup, planar emission, velocity alignment, clear, retirement with automatic release, and `sulfur_scene_instance_particles_pending`. Blue Lava consumes it through the `bluelava.scene.particles` component and the `scene_particles_emit`, `scene_particles_restart`, `scene_particles_clear`, `scene_particles_destroy` and `scene_particles_count` script functions. The platformer uses it for the dust trail, coin stars and brick debris. Proximity fading for the coin stars and Godot’s negative acceleration behavior remain open. Particles are simulated on the CPU, not through Graphics compute as proposed below. X3D `ParticleSystem` is not imported.
- **Projected decals: still missing.** The platformer still has no blob shadow.

## Missing capabilities

The platformer uses the particle emitter declarations in `<sulfur/scene.h>`. The acquired SDK has no generic scene decal descriptor, occurrence attachment, or projection and receiver filtering API.

1. **Particle emitters (Graphics or Scene)**
   - The original game emits billboard sprites for three effects:
     - a dust trail behind the running character;
     - stars around each coin;
     - debris when a brick breaks.
   - Each effect needs these parameters:
     - emission rate and burst count;
     - lifetime;
     - initial velocity and spread;
     - gravity;
     - scale and color over lifetime;
     - a textured billboard material;
     - local or world simulation space;
     - start, stop and restart control.
   - Simulation should run on the GPU through Graphics-owned compute, so that the CPU does not build per-particle geometry each frame. Rendering should go through the existing Vulkan scene renderer.
   - Scene documents should be able to declare emitters too. X3D's ParticleSystem component would then load through the existing document path.

2. **Projected decals (Scene)**
   - The original game projects a blob shadow texture under the character onto whatever surface lies beneath.
   - The decal is a box-projected texture with these properties:
     - an extent;
     - fade by normal angle;
     - albedo modulation;
     - a cull mask.
   - It is attached to a scene occurrence so that it follows the occurrence.

## Proposed public APIs

- `sulfur_status sulfur_scene_particles_create(sulfur_scene_instance *instance, uint32_t occurrence, const sulfur_scene_particle_desc *desc, sulfur_scene_particles **particles);`
- `sulfur_status sulfur_scene_particles_set_emitting(sulfur_scene_particles *particles, bool emitting);`
- `sulfur_status sulfur_scene_particles_restart(sulfur_scene_particles *particles);`
- `void sulfur_scene_particles_destroy(sulfur_scene_particles *particles);`
- `sulfur_status sulfur_scene_decal_create(sulfur_scene_instance *instance, uint32_t occurrence, const sulfur_scene_decal_desc *desc, sulfur_scene_decal **decal);`
- `void sulfur_scene_decal_destroy(sulfur_scene_decal *decal);`

## Blue Lava integration remaining

The `bluelava.scene.decal` component and character blob shadow need a Sulfur
projected decal API. Coin-star proximity fading needs support in Sulfur's
particle renderer.
