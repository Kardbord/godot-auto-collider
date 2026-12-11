# Unit tests for AutoColliderBaker: the pure BitMap-based polygon computation
# behind the AutoCollider system. Runs headless; constructs synthetic textures
# instead of loading assets.
#
# Coordinate expectations: opaque_to_polygons traces marching-squares contours
# along *pixel cell boundaries*, so a block of pixels x in [2..5] yields an
# outline spanning [2, 6] — pixel-area edges, not pixel indices. Polygons are
# centred on the texture origin (half of tex_size subtracted).
extends GutTest

const BAKER := preload("res://addons/auto_collider/auto_collider_baker.gd")
const CACHE := preload("res://addons/auto_collider/auto_collider_cache.gd")

# Kept at 1.0: RDP may shave features by up to epsilon px, and 2.0 measurably
# clipped a 4-px cap off a dilated blob (see AutoColliderBaker.DEFAULT_EPSILON).
const EPSILON := 1.0

## Synthetic res:// paths for test textures: make_key keys on resource_path, so
## test textures need one to produce production-shaped keys. Paths needn't
## exist — only the in-memory image is read.
var _texture_counter := 0


## Builds a w*h transparent texture with opaque white blocks. Pass pathless to
## get a texture with no res:// path (keys for it must come back empty).
func _texture(size: Vector2i, blocks: Array[Rect2i], pathless := false) -> ImageTexture:
	var img := Image.create(size.x, size.y, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	for block in blocks:
		for y in range(block.position.y, block.end.y):
			for x in range(block.position.x, block.end.x):
				img.set_pixel(x, y, Color(1, 1, 1, 1))
	var tex := ImageTexture.create_from_image(img)
	if not pathless:
		_texture_counter += 1
		tex.resource_path = "res://tests/gut/_baker_tex_%d.png" % _texture_counter
	return tex


func _bounds(points: PackedVector2Array) -> Rect2:
	var rect := Rect2(points[0], Vector2.ZERO)
	for p in points:
		rect = rect.expand(p)
	return rect


func _bake(texture: Texture2D, mode: int, inset: float = 0.0, epsilon: float = EPSILON) -> Array:
	return BAKER.bake_polygons(texture, false, Rect2(), mode, 8, inset, epsilon)


func test_rect_bounding_footprint() -> void:
	var polygons := _bake(_texture(Vector2i(100, 40), []), BAKER.Mode.RECT)
	assert_eq(polygons.size(), 1)
	var bounds := _bounds(polygons[0])
	assert_almost_eq(bounds.position, Vector2(-50, -20), Vector2(0.001, 0.001))
	assert_almost_eq(bounds.end, Vector2(50, 20), Vector2(0.001, 0.001))


func test_ngon_vertex_count_and_footprint() -> void:
	var polygons := _bake(_texture(Vector2i(100, 40), []), BAKER.Mode.NGON)
	assert_eq(polygons.size(), 1)
	assert_eq(polygons[0].size(), 8)
	var bounds := _bounds(polygons[0])
	assert_almost_eq(bounds.position, Vector2(-50, -20), Vector2(0.001, 0.001))
	assert_almost_eq(bounds.end, Vector2(50, 20), Vector2(0.001, 0.001))


func test_rect_inset_grows_footprint() -> void:
	var polygons := _bake(_texture(Vector2i(100, 40), []), BAKER.Mode.RECT, 10.0)
	var bounds := _bounds(polygons[0])
	assert_almost_eq(bounds.position, Vector2(-60, -30), Vector2(0.001, 0.001))
	assert_almost_eq(bounds.end, Vector2(60, 30), Vector2(0.001, 0.001))


func test_alpha_hull_traces_block_edges() -> void:
	# 8x8 image, solid block pixels (2..5, 2..5): cells [2, 6) on both axes.
	# Outline spans [2, 6], centred by half of 8 -> [-2, 2].
	var polygons := _bake(
		_texture(Vector2i(8, 8), [Rect2i(Vector2i(2, 2), Vector2i(4, 4))]), BAKER.Mode.ALPHA_HULL
	)
	assert_eq(polygons.size(), 1)
	var bounds := _bounds(polygons[0])
	assert_almost_eq(bounds.position, Vector2(-2, -2), Vector2(0.001, 0.001))
	assert_almost_eq(bounds.end, Vector2(2, 2), Vector2(0.001, 0.001))


func test_alpha_hull_is_contour_not_hull() -> void:
	# An L-shaped block (three rects forming an L). The notch is at
	# x in [3, 4), y in [4, 6) — a convex hull would fill it, the contour
	# trace keeps it: some outline vertex must sit inside the notch.
	var blocks: Array[Rect2i] = [
		Rect2i(Vector2i(1, 1), Vector2i(3, 3)),
		Rect2i(Vector2i(4, 1), Vector2i(3, 3)),
		Rect2i(Vector2i(1, 4), Vector2i(2, 2)),
	]
	var polygons := _bake(_texture(Vector2i(10, 10), blocks), BAKER.Mode.ALPHA_HULL)
	assert_eq(polygons.size(), 1)
	var notch_hit := false
	var half := 5.0
	for p in polygons[0]:
		if p.x >= 3 - half and p.x <= 4 - half and p.y >= 4 - half and p.y <= 6 - half:
			notch_hit = true
	assert_true(notch_hit)


func test_alpha_hull_disjoint_blobs_yield_multiple_polygons() -> void:
	var polygons := _bake(
		_texture(
			Vector2i(10, 10),
			[
				Rect2i(Vector2i(0, 0), Vector2i(3, 3)),
				Rect2i(Vector2i(6, 6), Vector2i(3, 3)),
			]
		),
		BAKER.Mode.ALPHA_HULL
	)
	assert_eq(polygons.size(), 2)


func test_alpha_hull_grow_mask_dilates_by_whole_pixels() -> void:
	# Block cells [2, 6) -> outline [2, 6] -> centred [-4, 0] on a 12px texture.
	# Growing by +2 dilates cells to [0, 8) -> centred [-6, 2].
	var polygons := _bake(
		_texture(Vector2i(12, 12), [Rect2i(Vector2i(2, 2), Vector2i(4, 4))]),
		BAKER.Mode.ALPHA_HULL,
		2.0
	)
	var bounds := _bounds(polygons[0])
	assert_almost_eq(bounds.position, Vector2(-6, -6), Vector2(0.001, 0.001))
	assert_almost_eq(bounds.end, Vector2(2, 2), Vector2(0.001, 0.001))


func test_alpha_hull_grow_mask_erodes_by_whole_pixels() -> void:
	# Block cells [2, 8) -> centred [-4, 2]. Eroding by -2 shrinks cells to
	# [4, 6) -> centred [-2, 0].
	var polygons := _bake(
		_texture(Vector2i(12, 12), [Rect2i(Vector2i(2, 2), Vector2i(6, 6))]),
		BAKER.Mode.ALPHA_HULL,
		-2.0
	)
	var bounds := _bounds(polygons[0])
	assert_almost_eq(bounds.position, Vector2(-2, -2), Vector2(0.001, 0.001))
	assert_almost_eq(bounds.end, Vector2(0, 0), Vector2(0.001, 0.001))


func test_fully_transparent_texture_falls_back_to_rect() -> void:
	var polygons := _bake(_texture(Vector2i(100, 40), []), BAKER.Mode.ALPHA_HULL)
	assert_eq(polygons.size(), 1)
	var bounds := _bounds(polygons[0])
	assert_almost_eq(bounds.position, Vector2(-50, -20), Vector2(0.001, 0.001))
	assert_almost_eq(bounds.end, Vector2(50, 20), Vector2(0.001, 0.001))


func test_region_bakes_only_the_region() -> void:
	# 16x16 texture with one block; region covers only the left 8 columns.
	# The polygon is centred on the REGION size (half (4, 8)).
	var img := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	for y in range(2, 6):
		for x in range(2, 6):
			img.set_pixel(x, y, Color(1, 1, 1, 1))
	var texture := ImageTexture.create_from_image(img)

	var polygons: Array = BAKER.bake_polygons(
		texture, true, Rect2(0, 0, 8, 16), BAKER.Mode.ALPHA_HULL, 8, 0.0, EPSILON
	)
	assert_eq(polygons.size(), 1)
	var bounds := _bounds(polygons[0])
	assert_almost_eq(bounds.position, Vector2(-2, -6), Vector2(0.001, 0.001))
	assert_almost_eq(bounds.end, Vector2(2, -2), Vector2(0.001, 0.001))


func test_make_key_distinguishes_all_shape_inputs() -> void:
	var texture := _texture(Vector2i(8, 8), [])
	var key := func(
		t: Texture2D, region: bool, rect: Rect2, mode: int, segments: int, inset: float, eps: float
	) -> String:
		return BAKER.make_key(t, region, rect, mode, segments, inset, eps)

	var base: String = key.call(texture, false, Rect2(), BAKER.Mode.ALPHA_HULL, 12, 0.0, EPSILON)
	assert_ne(base, "")
	assert_eq(key.call(texture, false, Rect2(), BAKER.Mode.ALPHA_HULL, 12, 0.0, EPSILON), base)
	assert_ne(key.call(texture, false, Rect2(), BAKER.Mode.RECT, 12, 0.0, EPSILON), base)
	assert_ne(
		key.call(texture, false, Rect2(), BAKER.Mode.ALPHA_HULL, 16, 0.0, EPSILON),
		base
	)
	assert_ne(
		key.call(texture, false, Rect2(), BAKER.Mode.ALPHA_HULL, 12, 1.0, EPSILON),
		base
	)
	assert_ne(key.call(texture, false, Rect2(), BAKER.Mode.ALPHA_HULL, 12, 0.0, 4.0), base)
	assert_ne(
		key.call(texture, true, Rect2(0, 0, 4, 8), BAKER.Mode.ALPHA_HULL, 12, 0.0, EPSILON),
		base
	)


func test_make_key_rejects_pathless_textures() -> void:
	# An explicitly pathless texture (no res:// path) cannot be baked, so its
	# key must be empty (the bake tool and runtime both skip/warn on it).
	var texture := _texture(Vector2i(8, 8), [], true)
	assert_eq(
		BAKER.make_key(texture, false, Rect2(), BAKER.Mode.ALPHA_HULL, 12, 0.0, EPSILON),
		""
	)


func test_cache_roundtrip_and_prune() -> void:
	var cache := CACHE.new()
	var key := BAKER.make_key(
		_texture(Vector2i(8, 8), []), false, Rect2(), BAKER.Mode.RECT, 12, 0.0, EPSILON
	)
	assert_false(cache.has_polygons(key))

	var polygons: Array[PackedVector2Array] = BAKER.bake_polygons(
		_texture(Vector2i(100, 40), []), false, Rect2(), BAKER.Mode.RECT, 12, 0.0, EPSILON
	)
	cache.set_polygons(key, polygons)
	assert_true(cache.has_polygons(key))
	assert_eq(cache.get_polygons(key).size(), 1)

	assert_eq(cache.prune([key]), 0)
	assert_eq(cache.prune(["stale|key"]), 1)
	assert_false(cache.has_polygons(key))