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

Full usage, configuration, and known-limitations documentation lives in
[addons/auto_collider/README.md](addons/auto_collider/README.md).

## Install (into any Godot 4 project)

Copy `addons/auto_collider/` into your project's `addons/` and enable
**AutoCollider** under *Project Settings → Plugins*. Optionally configure
*Baked Colliders* settings (`cache_path`, `skip_directories`) in Project
Settings.

## Development

This repository is itself a Godot project (with the plugin enabled) so you
can open it directly to iterate on the addon and run its tests.

- Tests are GUT suites under `tests/gut/`. Install the
  [GUT](https://github.com/bitwes/Gut) addon to run them (`addons/gut/` —
  fetched from the Asset Library; not vendored here).
- The committed cache starts empty; rebake after enabling to see it work
  (add a test scene or just save any scene containing an `AutoCollider`).
