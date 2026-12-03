# Sulfur Module Discovery Integration

## Required capability

No additional Sulfur capability is required for Blue Lava's metadata-only module registry.

## Architectural note

Blue Lava Core owns module descriptors, independent registries and explicit discovery providers. Sulfur Runtime remains the execution lifecycle and event infrastructure used later by active module instances.

## Outstanding Sulfur capabilities

Dynamic native module loading, a versioned native module ABI and module initialization ordering remain unimplemented and out of scope for this task. They must not be added to Sulfur or Blue Lava silently; any future generic host interface should be designed only after concrete module requirements exist.
