@tool
## AutoCollider plugin — editor half of the AutoCollider system.
##
## Scans every project scene that uses AutoCollider, bakes each unique
## settings key through AutoColliderBaker into the shared cache resource
## (default: addons/auto_collider/auto_collider_cache.tres, overridable via
## the ProjectSettings entry "baked_colliders/cache_path"), prunes cache
## entries that no scene references anymore, and saves the cache. Runs on
## every scene save (deferred, so it never fights the save) and via the
## manual menu entry Project -> Tools -> Rebake AutoCollider Polygons.
##
## The runtime component (auto_collider.gd) reads this cache and never
## computes. See auto_collider_baker.gd for the key format and the BitMap
## bake pipeline.
extends EditorPlugin

const MENU_ITEM := "Rebake AutoCollider Polygons"

## ProjectSettings entry for the scan's directory-name skip list.
const SKIP_SETTING_NAME := "baked_colliders/skip_directories"

## Default top-level directories the scan never enters: addons ships no
## AutoCollider usages, .godot is the engine cache, and external/ is
## compiler-linked C++ dependency lanes whose bundled test scenes reference
## scripts that only exist inside their own test projects (loading them
## spams "File not found" errors). Overridable per project via
## ProjectSettings; individual directories can also opt out of the scan (and
## of Godot's resource import entirely) by containing a .gdignore file.
const DEFAULT_SKIP_DIRECTORIES := ["addons", ".godot", "external"]


## The configured skip list, falling back to the defaults when the plugin has
## not registered the setting yet. Note: a serialized setting comes back as a
## PackedStringArray, which GDScript does NOT implicitly convert to Array —
## convert explicitly or the typed return raises a runtime error (this broke
## the whole bake write path once).
static func get_skip_directories() -> Array:
	if ProjectSettings.has_setting(SKIP_SETTING_NAME):
		return Array(ProjectSettings.get_setting(SKIP_SETTING_NAME))
	return Array(DEFAULT_SKIP_DIRECTORIES)


func _enter_tree() -> void:
	# Register the cache path setting so it shows up in Project Settings and
	# the component can find the cache even before the first editor save.
	if not ProjectSettings.has_setting(AutoColliderCache.SETTING_NAME):
		ProjectSettings.set_setting(
			AutoColliderCache.SETTING_NAME, AutoColliderCache.DEFAULT_CACHE_PATH
		)
	ProjectSettings.set_initial_value(
		AutoColliderCache.SETTING_NAME, AutoColliderCache.DEFAULT_CACHE_PATH
	)
	ProjectSettings.set_as_basic(AutoColliderCache.SETTING_NAME, true)

	# Same for the scan's directory skip list.
	if not ProjectSettings.has_setting(SKIP_SETTING_NAME):
		ProjectSettings.set_setting(SKIP_SETTING_NAME, DEFAULT_SKIP_DIRECTORIES)
	ProjectSettings.set_initial_value(SKIP_SETTING_NAME, DEFAULT_SKIP_DIRECTORIES)

	add_tool_menu_item(MENU_ITEM, rebake_all)
	scene_saved.connect(_on_scene_saved)


func _exit_tree() -> void:
	scene_saved.disconnect(_on_scene_saved)
	remove_tool_menu_item(MENU_ITEM)


func _on_scene_saved(filepath: String) -> void:
	# Deferred: the scene save may still be finishing; baking only reads scenes
	# and writes the (separate) cache file, so deferring is both safe and keeps
	# the save handler snappy.
	if not _scene_might_reference_auto_collider(filepath):
		return
	rebake_all.call_deferred()


## Cheap pre-filter for the save hook: the full rescan costs one load +
## instantiate per project scene, so skip it when the just-saved scene cannot
## reference AutoCollider at all. The component script's name appears in scene
## files as the ext_resource path; nothing else in a scene can pull this
## addon's component in.
static func _scene_might_reference_auto_collider(filepath: String) -> bool:
	return FileAccess.get_file_as_string(filepath).contains("auto_collider")


func rebake_all() -> void:
	var cache_path := AutoColliderCache.get_cache_path()
	var cache := _load_or_create_cache(cache_path)
	var specs := _scan_scene_specs("res://", get_skip_directories())

	for key: String in specs:
		var spec: Dictionary = specs[key]
		cache.set_polygons(
			key,
			AutoColliderBaker.bake_polygons(
				spec.texture,
				spec.region_enabled,
				spec.region_rect,
				spec.mode,
				spec.segments,
				spec.inset_px,
				spec.epsilon
			)
		)

	var pruned := cache.prune(specs.keys())
	var result := ResourceSaver.save(cache, cache_path)
	if result != OK:
		push_error(
			"AutoCollider Baker: failed to save cache to %s (error %d)." % [cache_path, result]
		)
		return
	print(
		(
			"AutoCollider Baker: baked %d unique collider key(s), pruned %d stale -> %s"
			% [specs.size(), pruned, cache_path]
		)
	)


## Walks every .tscn under `base` (minus skip dirs and .gdignore'd dirs),
## instantiates it outside the tree (so nothing fires _ready), and collects
## one spec per unique settings key. Each spec keeps the texture reference
## needed to bake. Static and parameterizable so tests can drive it against a
## fixture directory.
static func _scan_scene_specs(base: String, skip: Array) -> Dictionary:
	var specs := {}
	for scene_path in _find_scene_files(base, skip):
		var packed: PackedScene = load(scene_path)
		if packed == null:
			push_warning("AutoCollider Baker: could not load scene %s; skipping." % scene_path)
			continue
		var root := packed.instantiate()
		if root == null:
			push_warning(
				"AutoCollider Baker: could not instantiate scene %s; skipping." % scene_path
			)
			continue
		_collect_specs(root, scene_path, specs)
		root.free()
	return specs


static func _collect_specs(node: Node, scene_path: String, specs: Dictionary) -> void:
	if node is AutoCollider:
		var collider := node as AutoCollider
		var sprite := collider.get_parent() as Sprite2D
		if sprite == null or sprite.texture == null:
			push_warning(
				(
					"AutoCollider Baker: %s has an AutoCollider without a textured Sprite2D parent; skipping that node."
					% scene_path
				)
			)
		else:
			var key := AutoColliderBaker.make_key(
				sprite.texture,
				sprite.region_enabled,
				sprite.region_rect,
				collider.shape_mode,
				collider.segments,
				collider.inset_px,
				collider.polygon_epsilon
			)
			if key.is_empty():
				push_warning(
					(
						"AutoCollider Baker: %s uses a texture without a res:// path (cannot be baked); skipping that node."
						% scene_path
					)
				)
			elif not specs.has(key):
				specs[key] = {
					"texture": sprite.texture,
					"region_enabled": sprite.region_enabled,
					"region_rect": sprite.region_rect,
					"mode": collider.shape_mode,
					"segments": collider.segments,
					"inset_px": collider.inset_px,
					"epsilon": collider.polygon_epsilon,
				}
	for child in node.get_children():
		_collect_specs(child, scene_path, specs)


static func _find_scene_files(base: String, skip: Array) -> PackedStringArray:
	var files := PackedStringArray()
	var dir := DirAccess.open(base)
	if dir == null:
		return files
	dir.list_dir_begin()
	var entry := dir.get_next()
	while not entry.is_empty():
		var path := base.path_join(entry)
		if dir.current_is_dir():
			# Skip configured directory names, dot-directories (VCS/IDE metadata
			# that can never hold scenes), and honour .gdignore (Godot's own
			# "exclude this directory from the resource filesystem" marker) so a
			# directory opted out of imports is also opted out of the scan.
			if (
				not skip.has(entry)
				and not entry.begins_with(".")
				and not FileAccess.file_exists(path.path_join(".gdignore"))
			):
				files.append_array(_find_scene_files(path, skip))
		elif entry.get_extension() == "tscn":
			files.append(path)
		entry = dir.get_next()
	dir.list_dir_end()
	return files


func _load_or_create_cache(cache_path: String) -> AutoColliderCache:
	if FileAccess.file_exists(cache_path):
		var loaded: Resource = load(cache_path)
		if loaded is AutoColliderCache:
			return loaded
		push_warning(
			(
				"AutoCollider Baker: %s exists but is not an AutoColliderCache; recreating it."
				% cache_path
			)
		)
	return AutoColliderCache.new()
