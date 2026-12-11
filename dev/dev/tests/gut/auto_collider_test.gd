# Integration test for the AutoCollider component: on _ready it applies *baked*
# CollisionPolygon2Ds as DIRECT children of the nearest physics body, sized to
# match its parent Sprite2D. The bake step (AutoColliderBaker) runs in-test so
# these are self-contained: bake polygons for the test texture, place them in
# an AutoColliderCache, hand that cache to AutoCollider via its static seam.
# Runs headless under GUT with the brigrock GDExtension loaded.
#
# Coordinate expectations: baked contours trace pixel *cell boundaries*
# (marching squares), so a block of pixels x in [2..5] spans [2, 6] — see
# auto_collider_baker_test.gd.
extends GutTest

const AUTO_COLLIDER := preload("res://addons/auto_collider/auto_collider.gd")
const BAKER := preload("res://addons/auto_collider/auto_collider_baker.gd")
const CACHE := preload("res://addons/auto_collider/auto_collider_cache.gd")

# Matches AutoColliderBaker.DEFAULT_EPSILON; see the baker test for why 1.0.
const EPSILON := 1.0

## Synthetic res:// paths for test textures: make_key keys on resource_path,
## so baked test textures get distinct, production-shaped keys. The paths
## don't need to exist — only the in-memory image is read.
var _texture_counter := 0


func before_each() -> void:
	# Statics persist across cases; start each one clean.
	AUTO_COLLIDER.clear_cached_cache()


func after_each() -> void:
	AUTO_COLLIDER.clear_cached_cache()


## Builds [body -> sprite(tex_size) -> AutoCollider(mode)], bakes the sprite's
## settings into the test cache first, and returns the body.
## The sprite's visual footprint under the body is what the collider must match.
func _spawn(
	body: CollisionObject2D,
	tex_size: Vector2i,
	mode: String,
	sprite_pos: Vector2 = Vector2.ZERO,
	sprite_scale: Vector2 = Vector2.ONE,
	inset: float = 0.0,
	flip_h: bool = false,
	flip_v: bool = false,
	alpha_block: Rect2i = Rect2i(),
	texture: ImageTexture = null,
	skip_bake: bool = false
) -> CollisionObject2D:
	var img: Image
	if texture != null:
		img = texture.get_image()
	else:
		img = Image.create(tex_size.x, tex_size.y, false, Image.FORMAT_RGBA8)
		img.fill(Color(0, 0, 0, 0))
		if mode == "ALPHA_HULL":
			# Solid block inside a transparent border (gives the contour
			# something to trace: the transparent corners are ignored). Pass
			# alpha_block for an asymmetric one.
			var block := alpha_block
			if block.size == Vector2i.ZERO:
				block = Rect2i(
					Vector2i(2, 2), Vector2i(maxi(1, tex_size.x - 4), maxi(1, tex_size.y - 4))
				)
			for y in range(block.position.y, block.end.y):
				for x in range(block.position.x, block.end.x):
					img.set_pixel(x, y, Color(1, 1, 1, 1))
		else:
			img.fill(Color(1, 1, 1, 1))
	var tex := ImageTexture.create_from_image(img)
	_texture_counter += 1
	tex.resource_path = "res://tests/gut/_baked_collider_tex_%d.png" % _texture_counter

	var shape_mode := 0 if mode == "RECT" else (1 if mode == "NGON" else 2)

	if not skip_bake:
		if AUTO_COLLIDER._cache == null:
			AUTO_COLLIDER._cache = CACHE.new()
		var key: String = BAKER.make_key(tex, false, Rect2(), shape_mode, 8, inset, EPSILON)
		AUTO_COLLIDER._cache.set_polygons(
			key, BAKER.bake_polygons(tex, false, Rect2(), shape_mode, 8, inset, EPSILON)
		)

	var sprite := Sprite2D.new()
	sprite.texture = tex
	sprite.position = sprite_pos
	sprite.scale = sprite_scale
	sprite.flip_h = flip_h
	sprite.flip_v = flip_v

	var collider := Node2D.new()
	collider.set_script(AUTO_COLLIDER)
	collider.set("shape_mode", shape_mode)
	collider.set("segments", 8)
	collider.set("inset_px", inset)
	collider.set("polygon_epsilon", EPSILON)

	sprite.add_child(collider)
	body.add_child(sprite)
	add_child(body)  # entering the tree fires _ready
	return body


func _collider(body: Node) -> CollisionPolygon2D:
	# Generated names embed the owning AutoCollider's instance id, so find by
	# prefix instead of by exact name.
	for child in body.get_children():
		if String(child.name).begins_with("AutoColliderPolygon"):
			return child as CollisionPolygon2D
	return null


func _collider_count(body: Node) -> int:
	var count := 0
	for child in body.get_children():
		if String(child.name).begins_with("AutoColliderPolygon"):
			count += 1
	return count


func _bounds(points: PackedVector2Array) -> Rect2:
	var rect := Rect2(points[0], Vector2.ZERO)
	for p in points:
		rect = rect.expand(p)
	return rect


func test_rect_creates_direct_child_sized_to_sprite() -> void:
	var body: StaticBody2D = autoqfree(StaticBody2D.new())
	_spawn(body, Vector2i(100, 40), "RECT", Vector2(30, 10), Vector2.ONE)
	await get_tree().process_frame  # deferred add_child.run has run

	var poly := _collider(body)
	assert_not_null(poly)
	assert_same(poly.get_parent(), body)

	# Sprite footprint centred on body-local (30,10), half extents (50,20).
	var bounds := _bounds(poly.polygon)
	assert_almost_eq(bounds.position, Vector2(-20, -10), Vector2(0.001, 0.001))
	assert_almost_eq(bounds.end, Vector2(80, 30), Vector2(0.001, 0.001))


func test_sprite_scale_scales_collider() -> void:
	var body: StaticBody2D = autoqfree(StaticBody2D.new())
	_spawn(body, Vector2i(100, 40), "RECT", Vector2(30, 10), Vector2(2.0, 1.0))
	await get_tree().process_frame  # deferred add_child has run

	# Half extents (50,20) map through sprite scale (2,1) about centre (30,10).
	var bounds := _bounds(_collider(body).polygon)
	assert_almost_eq(bounds.position, Vector2(-70, -10), Vector2(0.001, 0.001))
	assert_almost_eq(bounds.end, Vector2(130, 30), Vector2(0.001, 0.001))


func test_ngon_stays_within_sprite_footprint() -> void:
	var body: StaticBody2D = autoqfree(StaticBody2D.new())
	_spawn(body, Vector2i(100, 40), "NGON", Vector2.ZERO, Vector2.ONE)
	await get_tree().process_frame  # deferred add_child has run

	var poly := _collider(body)
	var bounds := _bounds(poly.polygon)
	assert_almost_eq(bounds.position, Vector2(-50, -20), Vector2(0.001, 0.001))
	assert_almost_eq(bounds.end, Vector2(50, 20), Vector2(0.001, 0.001))
	assert_eq(poly.polygon.size(), 8)


func test_alpha_hull_ignores_transparent_corners() -> void:
	var body: StaticBody2D = autoqfree(StaticBody2D.new())
	# 8x8 image, solid block pixels (2..5, 2..5), transparent border everywhere
	# else. Cell edges [2, 6] centred by half of 8 -> [-2, 2] on both axes.
	_spawn(body, Vector2i(8, 8), "ALPHA_HULL", Vector2.ZERO, Vector2.ONE)
	await get_tree().process_frame

	var bounds := _bounds(_collider(body).polygon)
	assert_almost_eq(bounds.position, Vector2(-2, -2), Vector2(0.001, 0.001))
	assert_almost_eq(bounds.end, Vector2(2, 2), Vector2(0.001, 0.001))


func test_inset_grows_the_hitbox() -> void:
	var body: StaticBody2D = autoqfree(StaticBody2D.new())
	_spawn(body, Vector2i(100, 40), "RECT", Vector2.ZERO, Vector2.ONE, 10.0)
	await get_tree().process_frame

	# 100x40 rect grows by 10px each way -> half extents (60,30).
	var bounds := _bounds(_collider(body).polygon)
	assert_almost_eq(bounds.position, Vector2(-60, -30), Vector2(0.001, 0.001))
	assert_almost_eq(bounds.end, Vector2(60, 30), Vector2(0.001, 0.001))


func test_flip_h_mirrors_collider_about_sprite_origin() -> void:
	var body: StaticBody2D = autoqfree(StaticBody2D.new())
	# 8x8 image, opaque block x in [1..5], y in [2..6] (asymmetric in x).
	# Cell edges: x [1, 6], y [2, 7]; centred: x [-3, 2], y [-2, 3].
	# flip_h mirrors x to [-2, 3]; y stays [-2, 3].
	var block := Rect2i(Vector2i(1, 2), Vector2i(5, 5))
	_spawn(body, Vector2i(8, 8), "ALPHA_HULL", Vector2.ZERO, Vector2.ONE, 0.0, true, false, block)
	await get_tree().process_frame

	var bounds := _bounds(_collider(body).polygon)
	assert_almost_eq(bounds.position, Vector2(-2, -2), Vector2(0.001, 0.001))
	assert_almost_eq(bounds.end, Vector2(3, 3), Vector2(0.001, 0.001))


func test_flip_v_mirrors_collider_about_sprite_origin() -> void:
	var body: StaticBody2D = autoqfree(StaticBody2D.new())
	# Block y in [3..7] (asymmetric in y). Cell edges: y [3, 8] -> centred
	# [-1, 4] -> flip_v mirrors to [-4, 1]. x stays [-3, 2].
	var block := Rect2i(Vector2i(1, 3), Vector2i(5, 5))
	_spawn(body, Vector2i(8, 8), "ALPHA_HULL", Vector2.ZERO, Vector2.ONE, 0.0, false, true, block)
	await get_tree().process_frame

	var bounds := _bounds(_collider(body).polygon)
	assert_almost_eq(bounds.position, Vector2(-3, -4), Vector2(0.001, 0.001))
	assert_almost_eq(bounds.end, Vector2(2, 1), Vector2(0.001, 0.001))


func test_disjoint_blobs_attach_multiple_colliders() -> void:
	var body: StaticBody2D = autoqfree(StaticBody2D.new())
	# Two disjoint blobs in a 10x10 texture: the bake yields two polygons, so
	# the body gets two colliders with distinct instance-id-embedded names.
	var img := Image.create(10, 10, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	for block: Rect2i in [
		Rect2i(Vector2i(0, 0), Vector2i(3, 3)), Rect2i(Vector2i(6, 6), Vector2i(3, 3))
	]:
		for y in range(block.position.y, block.end.y):
			for x in range(block.position.x, block.end.x):
				img.set_pixel(x, y, Color(1, 1, 1, 1))
	_spawn(
		body,
		Vector2i(10, 10),
		"ALPHA_HULL",
		Vector2.ZERO,
		Vector2.ONE,
		0.0,
		false,
		false,
		Rect2i(),
		ImageTexture.create_from_image(img)
	)
	await get_tree().process_frame

	assert_eq(_collider_count(body), 2)
	# Both colliders present with distinct (instance-id-embedded) names.
	var names := {}
	for child in body.get_children():
		if String(child.name).begins_with("AutoColliderPolygon"):
			names[String(child.name)] = true
	assert_eq(names.size(), 2)


func test_missing_cache_entry_falls_back_to_rect() -> void:
	var body: StaticBody2D = autoqfree(StaticBody2D.new())
	# skip_bake: the cache has no entry for this key, so AutoCollider must
	# warn and fall back to the texture's bounding rect (8x8 -> [-4, 4]).
	var block := Rect2i(Vector2i(2, 2), Vector2i(4, 4))
	_spawn(
		body,
		Vector2i(8, 8),
		"ALPHA_HULL",
		Vector2.ZERO,
		Vector2.ONE,
		0.0,
		false,
		false,
		block,
		null,
		true
	)
	await get_tree().process_frame

	var poly := _collider(body)
	assert_not_null(poly)
	var bounds := _bounds(poly.polygon)
	assert_almost_eq(bounds.position, Vector2(-4, -4), Vector2(0.001, 0.001))
	assert_almost_eq(bounds.end, Vector2(4, 4), Vector2(0.001, 0.001))


func test_reentry_replaces_generated_polygons() -> void:
	var body: StaticBody2D = autoqfree(StaticBody2D.new())
	_spawn(body, Vector2i(8, 8), "ALPHA_HULL", Vector2.ZERO, Vector2.ONE)
	await get_tree().process_frame
	assert_eq(_collider_count(body), 1)

	# Remove the AutoCollider node, then re-add an identical one: the new
	# apply must sweep away the old generated polygons (idempotent re-entry).
	var sprite := body.get_child(0) as Sprite2D
	var old_collider := sprite.get_child(0)
	sprite.remove_child(old_collider)
	old_collider.free()

	var replacement := Node2D.new()
	replacement.set_script(AUTO_COLLIDER)
	replacement.set("shape_mode", 2)
	replacement.set("segments", 8)
	replacement.set("inset_px", 0.0)
	replacement.set("polygon_epsilon", EPSILON)
	sprite.add_child(replacement)
	await get_tree().process_frame
	await get_tree().process_frame  # old queue_freed polygons reaped; new attached

	assert_eq(_collider_count(body), 1)