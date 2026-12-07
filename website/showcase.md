# Projects and showcase

These demonstrations come from Blue Lava’s integration tests. The gallery lists verifiable examples from the engine checkout.

## Scene study

This scene uses a camera, directional lights, materials, and primitive geometry. The image was captured from Blue Lava’s offscreen Scene Presentation provider using the same render and pixel readback path as the integration test.

<figure class="showcase-capture"><img src="assets/scene-study.webp" width="960" height="640" alt="Three lit solids on pedestals, rendered in Blue Lava against a dark blue background."></figure>

[Scene document source](assets/scene-study.x3d)

## Offscreen scene presentation

Blue Lava loads a synthetic scene through the generic Scene Document API, presents it to an offscreen Vulkan target, changes cameras, and checks the pixels it renders. The test also exercises pointer input against a resized presentation.

<figure class="showcase-capture"><img src="assets/offscreen-scene.webp" width="480" height="480" alt="Red box on a blue field, rendered by the offscreen Scene integration test."></figure>

[Scene presentation integration test](https://github.com/totalknowledge/blue-lava/blob/main/modules/scene/source/bluelava/modules/scene/presentation_sulfur_provider_test.d)

```bash
bazel test //modules/scene:scene_presentation_sulfur_test
```

## GPU compute

The compute test loads a synthetic SPIR-V program and verifies that its dispatch scales and offsets the input buffer as expected. It uses the Compute provider without a window.

[Compute integration test](https://github.com/totalknowledge/blue-lava/blob/main/modules/compute/source/bluelava/modules/compute/sulfur_provider_test.d)

```bash
bazel test //modules/compute:compute_sulfur_test
```

## Game content and prefabs

The Player integration tests build a small Wardrobe fixture, open it read-only, and instantiate its startup prefab in a running domain. This exercises the same manifest, resource, and component paths used by an installed game.

[Player integration test](https://github.com/totalknowledge/blue-lava/blob/main/player/source/bluelava/player/player_test.d)

## Add a project

If you build something with Blue Lava, open a [GitHub issue](https://github.com/totalknowledge/blue-lava/issues) or submit a pull request for this page. Include the project name, an implementation or project URL, the Blue Lava capabilities it uses, and licensed imagery if available.
