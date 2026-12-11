@tool
class_name AutoColliderCache
extends Resource

## AutoColliderCache
##
## Storage half of the AutoCollider system. Maps each unique collider settings
## key (see AutoColliderBaker.make_key) to its baked collision polygons, which
## live in texture-pixel space centred on the sprite origin.
##
## Written only by the AutoCollider editor plugin (this addon) and read by the
## AutoCollider runtime component (auto_collider.gd). At runtime this file is
## the sole source of collider shapes: keep it committed, and rebake after
## changing any shape-affecting sprite property.
##
## @tool because the runtime component's editor preview and the bake plugin
## both load this resource in the editor.

## Where the cache file lives. Overridable per project via ProjectSettings;
## the plugin registers the default below when it starts.
const SETTING_NAME := "baked_colliders/cache_path"
const DEFAULT_CACHE_PATH := "res://addons/auto_collider/auto_collider_cache.tres"

## Key (String, from AutoColliderBaker.make_key) -> Array of PackedVector2Array,
## one polygon per opaque blob of the sprite's alpha.
@export var entries: Dictionary = {}


## The project's configured cache path. Falls back to DEFAULT_CACHE_PATH when
## the plugin has not registered the setting yet (e.g. runtime in a project
## that never saved ProjectSettings with the plugin enabled).
static func get_cache_path() -> String:
	if ProjectSettings.has_setting(SETTING_NAME):
		return ProjectSettings.get_setting(SETTING_NAME)
	return DEFAULT_CACHE_PATH


func has_polygons(key: String) -> bool:
	return entries.has(key)


## The polygons stored under `key`, or an empty Array when the key is absent.
func get_polygons(key: String) -> Array:
	return entries.get(key, [])


func set_polygons(key: String, polygons: Array[PackedVector2Array]) -> void:
	entries[key] = polygons


## Drops every entry whose key is not in `valid_keys` (the keys the scenes
## currently reference). Keeps the cache free of stale entries. Returns the
## number of entries removed.
## Limitation: "referenced" means referenced by a SCENE — colliders for
## sprites constructed purely in code (same key scheme) get pruned on every
## rebake and would then fall back to bounding rects. If you ever spawn
## AutoColliders in code, either keep a (possibly empty) scene referencing
## each key's settings, or stop pruning.
func prune(valid_keys: Array) -> int:
	var removed := 0
	for key: String in entries.keys():
		if not valid_keys.has(key):
			entries.erase(key)
			removed += 1
	return removed
