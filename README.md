# godot-auto-collider

Bakes collision polygons from sprite alpha channels in the editor and applies
them cheaply at runtime. A Godot 4 editor plugin + runtime component.

## What it does

- **Editor:** an `AutoCollider` node under any `Sprite2D` inside a physics
  body previews its collision shape live. On every scene save (or manually
  via *Project → Tools → Rebake AutoCollider Polygons*), the plugin scans all
  scenes, traces each unique sprite's alpha silhouette once through Godot's
  `BitMap` pipeline (`create_from_image_alpha` → `grow_mask` →
  `opaque_to_polygons`), and stores the result in a committed cache resource.
- **Runtime:** the component looks its settings up in the cache by key,
  mirrors flips, maps the polygons into the body's space, and attaches
  `CollisionPolygon2D`s — a dictionary hit per instance, no per-pixel work,
  ever.
- **Resizing, scaling, rotating, flipping sprites need no rebake**; only
  shape-affecting properties (texture, region, inset, mode, segments,
  epsilon) are part of the key, and a cache miss falls back to a bounding
  rect with a loud warning naming the rebake action.

## Install (into any Godot 4 project)

This repository's **root is the addon** — it is not a Godot project you open.
Add it under your project's `addons/auto_collider/` (anything under
`dev/` is a `.gdignore`-d development harness and is inert when included):

```sh
git submodule add https://github.com/<you>/godot-auto-collider.git addons/auto_collider
```

Then enable **AutoCollider** under *Project Settings → Plugins*. Optionally
configure *Baked Colliders* settings (`cache_path`, `skip_directories`) in
Project Settings. (Or just copy this repo's root contents into
`addons/auto_collider/`; a versioned image of the addon's own source works
exactly the same.)

## Pieces

| File | Role |
|---|---|
| `auto_collider.gd` | **Runtime applier** (`AutoCollider` node). Reads baked polygons from the cache, mirrors them for flipped sprites, maps them into the physics body's space, and attaches `CollisionPolygon2D`s. Never computes. |
| `auto_collider_baker.gd` | **Pure computation** (`AutoColliderBaker`). Sprite settings → polygons via Godot's `BitMap` pipeline (`create_from_image_alpha` → `grow_mask` → `opaque_to_polygons`). Editor-only. |
| `auto_collider_cache.gd` / `.tres` | **Storage** (`AutoColliderCache` resource). Key → polygons dictionary. Committed to the repo; runtime reads it, the plugin writes it. |
| `auto_collider_baker_plugin.gd` | **Editor tool**. Scans all scenes for `AutoCollider` usage and bakes every unique settings key into the cache. |

## Usage

1. Add an `AutoCollider` node as a child of any `Sprite2D` that sits inside a
   physics body (`CollisionObject2D`). Tune `shape_mode` (`RECT`, `NGON`,
   `ALPHA_HULL`), `inset_px`, `segments`, and `polygon_epsilon`. The editor
   preview (yellow outline) shows the collider shape live.
2. Run **Project → Tools → Rebake AutoCollider Polygons** (or just save the
   scene — the plugin rebakes on every scene save).
3. Play. The runtime component looks its settings up in the cache by key and
   attaches colliders.

### What needs a rebake vs. what doesn't

Resizing, scaling, rotating, moving, and flipping sprites need **no** rebake —
those are applied by the runtime's live sprite→body transform. Only
shape-affecting properties are part of the cache key: texture, region rect,
`inset_px`, `shape_mode`, `segments`, `polygon_epsilon`. Changing any of them
is a cache miss: the collider falls back to a bounding rect with a loud
warning naming the rebake command.

### Scan configuration (Project Settings → Baked Colliders)

- **Cache Path** (`baked_colliders/cache_path`): where the cache lives;
  default `res://addons/auto_collider/auto_collider_cache.tres`. One cache per
  project; it is generated data but should be committed so runtime doesn't
  need to bake.
- **Skip Directories** (`baked_colliders/skip_directories`): top-level
  directory names the scene scan never enters. Defaults to `addons`, `.godot`,
  `external` (dependency lanes bundle scenes referencing scripts that only
  exist in their own test projects). Note these are directory *names*, matched
  at any depth under `res://`.

Additionally, the scan honours Godot's own **`.gdignore`** convention: a
directory containing a `.gdignore` file is skipped by the bake scan (and by
Godot's resource import entirely), so dropping one into e.g. `external/`
opts it out with zero configuration.

### Epsilon guidance

`polygon_epsilon` controls Ramer-Douglas-Peucker simplification of the traced
contour. RDP may shave features by up to `epsilon` pixels: the default 1.0
preserves silhouettes at ~60% of the vertex count of unsimplified tracing;
values ≥ 2.0 measurably clip thin features. Raise it only for a specific
sprite with a vertex-count problem, then rebake.

## How it works

- **Cache key** (`AutoColliderBaker.make_key`): `v1|<texture path>|<region>|
  <mode>|<segments>|<inset>|<epsilon>` — every shape-affecting input, so an
  edited property is a miss, never stale data.
- **Bake**: alpha threshold 8/255 → optional morphological inset (whole
  pixels) → marching-squares contours + RDP simplification. Disjoint opaque
  blobs yield multiple polygons; the runtime attaches one
  `CollisionPolygon2D` per blob (`AutoColliderPolygon`, `AutoColliderPolygon2`, …).
- **Runtime**: cache lookup by key → flip mirroring in texture space →
  sprite→body transform → deferred swap (old colliders removed before new ones
  attach, so names stay stable and re-entry is idempotent).

## Development

Contributors work in the separate Godot project at `dev/dev/`, which is
`.gdignore`-d at the `dev/` level so it never ships with the addon or breaks a
consumer's editor. Open `dev/dev/` in the Godot editor to iterate and run the
suite.

- **Tests** are GUT suites under `dev/dev/tests/gut/` (bake pipeline, scan
  seam/spec collection, runtime mapping/flips/multi-polygon/re-entry).
- **GUT** is vendored at `dev/dev/addons/gut/`.
- The dev project sees the addon at `res://addons/auto_collider` through a
  **symlink to this repo root**. Create it once:
  ```sh
  cd dev/dev/addons && ln -s ../../../ auto_collider
  ```
- The committed cache starts empty; rebake after enabling to see it work
  (add a test scene or just save any scene containing an `AutoCollider`).

## Known limitations

- **One AutoCollider per physics body.** Generated collider names embed the
  component's instance id so multiple components never fight over node names,
  but re-entry sweeping is prefix-based: a second AutoCollider under the same
  body has its polygons removed whenever the first re-enters the tree. A
  runtime warning fires when this configuration is detected. Give each sprite
  its own body for multi-part objects.
- **Prune is scene-driven.** The rebake prunes cache entries no *scene*
  references; colliders for sprites constructed purely in code would be
  pruned away and fall back to bounding rects (see `AutoColliderCache.prune`).
- **Rebake rescans the whole project** whenever a scene that references
  AutoCollider is saved (scenes that don't reference it are filtered out
  cheaply). Editor-only cost.