# Tests for the AutoCollider EditorPlugin: the scene-file walker (skip list,
# .gdignore, dot-directories), spec collection (in-memory, no disk), the
# save-hook pre-filter, and the skip-list accessor's return type.
#
# Disk contact is deliberately minimal: the walker test writes tiny text
# stubs that nothing ever LOADS (the walker only lists paths, and the stubs'
# contents are only read as text by the save-hook pre-filter), in a
# dot-directory the importer ignores. Everything else — spec collection —
# runs against in-memory node trees with synthetic-path textures, so no
# resource loading happens in tests at all. (The load/instantiate step of
# _scan_scene_specs is engine wiring around the tested parts and is not
# covered headless.)
#
# The accessor's type assertion is a regression guard: ProjectSettings returns
# a PackedStringArray for the serialized setting, and GDScript does not
# implicitly convert packed arrays to Array — passing one through the typed
# Array chain aborted the whole bake write path (found by review, B1).
extends GutTest

const PLUGIN := preload("res://addons/auto_collider/auto_collider_baker_plugin.gd")

const FIXTURE_ROOT := "res://tests/.tmp_plugin_fixture"

# Key template for the component defaults (mode ALPHA_HULL, 12 segments, no
# inset, epsilon 1.0); %s takes the synthetic texture's resource_path.
const KEY_TEMPLATE := "v1|%s|-|2|12|0.0|1.0"

## Counter for distinct synthetic texture paths (make_key keys on
## resource_path, so each test texture needs a unique path).
var _texture_counter := 0


func before_each() -> void:
	DirAccess.make_dir_recursive_absolute(FIXTURE_ROOT + "/keep")
	DirAccess.make_dir_recursive_absolute(FIXTURE_ROOT + "/skipme")
	DirAccess.make_dir_recursive_absolute(FIXTURE_ROOT + "/ignored")
	DirAccess.make_dir_recursive_absolute(FIXTURE_ROOT + "/.hiddendir")
	# Walker stubs: the walker lists paths and never reads contents, so the
	# text is only meaningful for the save-hook pre-filter test.
	_write_file(FIXTURE_ROOT + "/keep/scene_a.tscn", "[stub] auto_collider\n")
	_write_file(FIXTURE_ROOT + "/skipme/scene_b.tscn", "[stub]\n")
	_write_file(FIXTURE_ROOT + "/ignored/scene_c.tscn", "[stub]\n")
	_write_file(FIXTURE_ROOT + "/ignored/.gdignore", "")
	_write_file(FIXTURE_ROOT + "/.hiddendir/scene_d.tscn", "[stub]\n")
	_write_file(FIXTURE_ROOT + "/scene_e.tscn", "[stub]\n")
	_write_file(FIXTURE_ROOT + "/skipme/.gdignore", "")


func after_each() -> void:
	_remove_dir_recursive(FIXTURE_ROOT)
	var parent := DirAccess.open(FIXTURE_ROOT.get_base_dir())
	if parent != null:
		parent.remove(FIXTURE_ROOT.get_file())
	# Cleanup must actually succeed: fail loudly rather than leaving fixtures
	# behind between runs.
	assert_false(DirAccess.dir_exists_absolute(FIXTURE_ROOT))


func _write_file(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	assert_not_null(file)
	file.store_string(text)
	file.close()


## In-memory texture with a synthetic res:// path (make_key keys on
## resource_path; the path need not exist).
func _texture() -> ImageTexture:
	var img := Image.create(8, 8, false, Image.FORMAT_RGBA8)
	img.fill(Color(1, 1, 1, 1))
	var tex := ImageTexture.create_from_image(img)
	_texture_counter += 1
	tex.resource_path = "res://tests/_baker_tex_%d.png" % _texture_counter
	return tex


## Builds an in-memory [body -> sprite -> AutoCollider] tree (never enters the
## tree, so no _ready fires).
func _collider_tree(texture: Texture2D, inset: float = 0.0) -> StaticBody2D:
	var body := StaticBody2D.new()
	var sprite := Sprite2D.new()
	sprite.texture = texture
	var collider := Node2D.new()
	collider.set_script(preload("res://addons/auto_collider/auto_collider.gd"))
	collider.set("inset_px", inset)
	sprite.add_child(collider)
	body.add_child(sprite)
	return body


func _remove_dir_recursive(path: String) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	# Godot's directory listing HIDES dot-files by default (verified empirically:
	# a .gdignore was invisible to get_next()). Without this, the fixture's
	# .gdignore files never get deleted, the subdirs never empty out, and the
	# removal cascade fails with the whole directory left behind.
	dir.include_hidden = true
	# Collect all entries FIRST: removing entries while iterating get_next()
	# is unreliable and silently skips some.
	var entries := PackedStringArray()
	dir.list_dir_begin()
	var entry := dir.get_next()
	while not entry.is_empty():
		entries.append(entry)
		entry = dir.get_next()
	dir.list_dir_end()
	# Pass 1: recurse into subdirectories and remove plain files.
	var subdirs := PackedStringArray()
	for entry_name in entries:
		if dir.dir_exists(entry_name):
			subdirs.append(entry_name)
			_remove_dir_recursive(path.path_join(entry_name))
		else:
			dir.remove(entry_name)
	# Pass 2: the subdirectories are now empty — remove them too, or the
	# top-level remove fails silently and fixtures leak between runs.
	for entry_name in subdirs:
		dir.remove(entry_name)


func _file_names(files: PackedStringArray) -> PackedStringArray:
	var names := PackedStringArray()
	for path in files:
		names.append(path.get_file())
	return names


func test_find_scene_files_honours_skip_gdignore_and_dot_dirs() -> void:
	var files := PLUGIN._find_scene_files(FIXTURE_ROOT, ["skipme"])
	var names := _file_names(files)
	assert_eq(files.size(), 2)
	assert_true(names.has("scene_a.tscn"))
	assert_true(names.has("scene_e.tscn"))
	assert_false(names.has("scene_b.tscn"))
	assert_false(names.has("scene_c.tscn"))
	assert_false(names.has("scene_d.tscn"))


func test_collect_specs_builds_spec_from_node_tree() -> void:
	var tex := _texture()
	var body: StaticBody2D = autofree(_collider_tree(tex))
	var specs := {}
	PLUGIN._collect_specs(body, "memory://fake.tscn", specs)

	# The spec key follows the make_key format; built here from the template
	# (not from make_key) so the format itself stays pinned.
	var expected_key := KEY_TEMPLATE % tex.resource_path
	assert_eq(specs.size(), 1)
	assert_true(specs.has(expected_key))
	var spec: Dictionary = specs[expected_key]
	assert_eq((spec.texture as Texture2D).resource_path, tex.resource_path)
	assert_false(spec.region_enabled)
	assert_eq(spec.mode, 2)  # ALPHA_HULL
	assert_eq(spec.segments, 12)
	assert_eq(spec.inset_px, 0.0)
	assert_eq(spec.epsilon, 1.0)


func test_collect_specs_dedupes_same_settings_and_splits_different() -> void:
	# make_key includes the texture PATH, so trees dedupe only when they share
	# the same texture object (hence one shared texture for the same-settings
	# pair).
	var shared_tex := _texture()
	var other_tex := _texture()
	var specs := {}
	var same_a: StaticBody2D = autofree(_collider_tree(shared_tex))
	var same_b: StaticBody2D = autofree(_collider_tree(shared_tex))  # same texture, same settings
	var different: StaticBody2D = autofree(_collider_tree(other_tex, 2.0))
	var same_c: StaticBody2D = autofree(_collider_tree(other_tex, 2.0))

	PLUGIN._collect_specs(same_a, "a.tscn", specs)
	PLUGIN._collect_specs(same_b, "b.tscn", specs)
	PLUGIN._collect_specs(different, "c.tscn", specs)
	PLUGIN._collect_specs(same_c, "d.tscn", specs)

	assert_eq(specs.size(), 2)
	assert_true(specs.has(KEY_TEMPLATE % shared_tex.resource_path))
	# Different inset -> different key (2.0 in the inset slot).
	assert_true(specs.has("v1|%s|-|2|12|2.0|1.0" % other_tex.resource_path))


func test_get_skip_directories_returns_plain_array() -> void:
	var skip := PLUGIN.get_skip_directories()
	# B1 regression guard: ProjectSettings stores a PackedStringArray, which
	# must be converted before entering the typed Array chain.
	assert_true(skip is Array)
	assert_true(skip.has("addons"))
	assert_true(skip.has(".godot"))
	assert_true(skip.has("external"))


func test_save_hook_prefilter_rejects_non_collider_scenes() -> void:
	assert_true(PLUGIN._scene_might_reference_auto_collider(FIXTURE_ROOT + "/keep/scene_a.tscn"))
	assert_false(PLUGIN._scene_might_reference_auto_collider(FIXTURE_ROOT + "/scene_e.tscn"))