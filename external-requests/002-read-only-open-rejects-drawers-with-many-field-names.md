# 002. Read-only open rejects a drawer whose records use a few more distinct field names

## Defect

A drawer written and checkpointed by a read-write handle fails to open read-only with:

```
Drawer 'shader' has data inconsistent with its primary index
```

The error comes from `validate_read_only_data` (`embedded/src/wrdb_lib/drawer/metadata.rs`). The data is valid: the same records open and read back correctly when they use fewer distinct field names.

## Reproduction

Blue Lava's `//integrations/wardrobe:bluelava_wardrobe_test` (shader record round trip) does the following:

1. Opens a new database read-write.
2. Upserts two records into the `shader` drawer through `wardrobe_cabi_execute_bson`, filtered by `Pointer`.
3. Closes the database, then opens and closes it read-write once more as a checkpoint.
4. Opens it read-only.

With the records Blue Lava writes today, step 4 succeeds. Adding new distinct field names to the records makes step 4 fail deterministically, at the top level or inside a nested document. Rechecked on 2026-12-06 against Wardrobe main `c42a79c`: three extra field names in the stage subdocuments (`probeA`, `probeB`, `probeC`) fail with the error above.

The failure does not depend on size. Making a string value hundreds of bytes longer, or repeating an existing field name in another place, still opens. Only a new distinct name triggers it.

## Expected behavior

A database that a read-write handle wrote and checkpointed opens read-only, whatever the number of distinct field names its records use.

## Impact on Blue Lava

Installed game databases are opened read-only. Any drawer whose records grow by a few field names, such as shader definitions, prefabs, manifests or game-specific records, would stop opening for play. Blue Lava's current shader records fit, so nothing fails today, but the limit constrains every future schema change. Blue Lava does not work around it by renaming or packing fields.


## Gameplay scripting verification

A Wardrobe test game with four script definitions reproduced the same failure in the
`script` drawer when a system descriptor wrote every optional field, including defaults.
The gameplay schema omits default values on write. Authored records with many distinct
optional properties or configuration keys still need the underlying Wardrobe fix.

## Input and UI verification

An end-to-end Wardrobe game with two rich records in the `ui` drawer (`@ui:hud` and
`@ui:settings`) reproduced the same read-only open error (`Drawer 'ui' has data inconsistent
with its primary index`) even after omitting all default-valued fields on write. Single rich
`ui` records and multi-instance instantiation of one stored UI definition open read-only
cleanly, while multi-record `ui` drawers with diverse control schemas remain constrained by
this upstream Wardrobe defect.

## Draw shader buffer declarations

Adding a `drawBuffers` declaration with a `defaultResource` to a shader in the two-record
fixture also reproduced the read-only `shader` drawer error with the installed Wardrobe SDK.
The new declaration round-trips through a read-write handle. The existing read-only test
covers shader records without the optional declaration.
