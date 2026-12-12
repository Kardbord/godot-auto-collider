@tool
## AutoCollider
##
## Runtime half of the AutoCollider system: applies *baked* collision polygons
## to its parent Sprite2D. The heavy computation (image scan, contour trace,
## inset) lives in AutoColliderBaker and runs in the editor via the AutoCollider
## plugin (this addon), which writes the shared cache at
## res://addons/auto_collider/auto_collider_cache.tres (overridable via the
## ProjectSettings entry "baked_colliders/cache_path" — see
## AutoColliderCache.get_cache_path). At runtime this node looks up its
## settings key in that cache, mirrors the baked texture-space polygons for
## flips, maps them into the body's local space, and attaches one
## CollisionPolygon2D per baked polygon as a DIRECT child of the nearest
## CollisionObject2D. Re-entering the tree replaces previously attached
## polygons, so re-entry is idempotent.
##
## Cache misses fall back to the texture's bounding rect with a loud warning:
## run Project -> Tools -> Rebake AutoCollider Polygons. Resizing, scaling,
## moving, rotating and flipping sprites need NO rebake — those live in the
## sprite-to-body mapping. Only shape-affecting properties (texture, region,
## inset_px, shape_mode, segments, polygon_epsilon) are part of the cache key.
##
## Physics rule it exists to honour: a collision shape must be a direct child
## of its CollisionObject2D, and its geometry is built as plain data so the
## physics body (and everything above it) never carries a scale. Size is
## expressed through the sprite — its scale / texture / region — never through
## the body's transform.
##
## @tool behaviour: in the editor this node paints the baked polygons (via
## _draw); a key that is not in the cache yet is live-computed through
## AutoColliderBaker so previews stay accurate before the first rebake. It
## deliberately never creates a physics node in the editor — generation is
## runtime-only, so nothing gets serialized into the scene on save.
class_name AutoCollider
extends Node2D

## Which polygon shape to bake and apply.
@export_enum("RECT", "NGON", "ALPHA_HULL") var shape_mode: int = AutoColliderBaker.Mode.ALPHA_HULL:
	set(value):
		shape_mode = value
		queue_redraw()

## NGON only: number of vertices of the inscribed ellipse.
@export_range(3, 64, 1) var segments: int = 12:
	set(value):
		segments = value
		queue_redraw()

## Grow (positive) or shrink (negative) the hitbox by this many texture pixels,
## applied before the sprite's scale. 0 = exactly the sprite's visual footprint.
## Fractional insets on ALPHA_HULL round to whole pixels (morphological inset).
@export var inset_px: float = 0.0:
	set(value):
		inset_px = value
		queue_redraw()

## ALPHA_HULL only: RDP simplification for the baked contours. Higher = fewer
## vertices = looser fit = cheaper physics. Part of the cache key: changing it
## requires a rebake.
@export_range(0.0, 32.0, 0.1, "or_greater")
var polygon_epsilon: float = AutoColliderBaker.DEFAULT_EPSILON:
	set(value):
		polygon_epsilon = value
		queue_redraw()

## Name prefix of the generated polygon nodes on the body. Generated names
## embed this node's instance id (AutoColliderPolygon_<id>, plus _<n> for
## additional polygons of the same blob set) so two AutoColliders under one
## body never fight over the same name — Godot silently replaces a conflicting
## name with a dummy "@..." name, which would break the re-entry sweep.
## Re-entry replacement still sweeps the whole COLLIDER_NAME prefix, which is
## why one AutoCollider per body is the supported configuration (a warning
## fires otherwise — see _apply_baked_polygons).
const COLLIDER_NAME := "AutoColliderPolygon"
## Warn-once flag for the multiple-AutoColliders-per-body detection.
var _warned_shared_body := false

## Test/editor seam: the loaded cache. Tests assign a cache directly and call
## clear_cached_cache() between cases; production loads the configured cache
## path (AutoColliderCache.get_cache_path) once.
static var _cache: AutoColliderCache
static var _cache_load_attempted := false

## Warn-once guards so hundreds of unbaked asteroids don't spam the console.
static var _warned_missing_cache := false
static var _warned_keys := {}


func _ready() -> void:
	if Engine.is_editor_hint():
		# Editor: show the live preview via _draw, but never build the physics node
		# here — a node added in the editor would be serialized into the scene.
		queue_redraw()
		return
	_apply_baked_polygons()


## Editor-only: flips are plain Sprite2D properties — changing them fires no
## transform notification and nothing repaints this node — so poll for changes
## and keep the preview honest while the sprite is being edited.
func _process(_delta: float) -> void:
	if not Engine.is_editor_hint():
		return
	var sprite := get_parent() as Sprite2D
	if sprite == null:
		return
	if sprite.flip_h != _preview_flip_h or sprite.flip_v != _preview_flip_v:
		_preview_flip_h = sprite.flip_h
		_preview_flip_v = sprite.flip_v
		queue_redraw()


## Cached flip state for the editor-only preview poll (see _process).
var _preview_flip_h := false
var _preview_flip_v := false


## Editor-only: paint the baked polygons over the sprite so they can be tuned
## without running the game. Drawn in this node's space, which inherits the
## sprite's transform, so the texture-pixel polygons render at the sprite's
## scale. A cache miss is live-computed (editor-only cost) so previews work
## before the first rebake.
func _draw() -> void:
	if not Engine.is_editor_hint():
		return
	var sprite := get_parent() as Sprite2D
	if sprite == null or sprite.texture == null:
		return
	var key := _settings_key()
	var polygons := _cached_polygons(key)
	if polygons.is_empty():
		polygons = AutoColliderBaker.bake_polygons(
			sprite.texture,
			sprite.region_enabled,
			sprite.region_rect,
			shape_mode,
			segments,
			inset_px,
			polygon_epsilon
		)
	polygons = _flip_polygons(polygons, sprite)
	for points: PackedVector2Array in polygons:
		if points.is_empty():
			continue
		var closed := points.duplicate()
		closed.append(points[0])
		draw_polyline(closed, PREVIEW_OUTLINE, 1.5)
		draw_colored_polygon(points, PREVIEW_FILL)


## Editor preview tints (never drawn at runtime).
const PREVIEW_OUTLINE := Color(1.0, 0.95, 0.35)
const PREVIEW_FILL := Color(1.0, 0.95, 0.35, 0.12)


## Mirrors texture-space polygons for flip_h / flip_v. Those flags mirror the
## drawn texture about the sprite origin but are NOT part of the node
## transform, so nothing else carries them: both the runtime attach and the
## editor preview must mirror the baked polygons manually to stay on the
## flipped visual. Applied in sprite-local space, before any body-space
## mapping. (Position, rotation and scale ARE node transforms — they need no
## handling here.)
func _flip_polygons(polygons: Array, sprite: Sprite2D) -> Array:
	if not (sprite.flip_h or sprite.flip_v):
		return polygons
	var flip_x := -1.0 if sprite.flip_h else 1.0
	var flip_y := -1.0 if sprite.flip_v else 1.0
	var out: Array = []
	for polygon in polygons:
		var mirrored := PackedVector2Array()
		for p in polygon:
			mirrored.append(Vector2(p.x * flip_x, p.y * flip_y))
		out.append(mirrored)
	return out


## Cache key from this component's current settings. Textures without a
## res:// path (built at runtime) cannot be baked and yield "".
func _settings_key() -> String:
	var sprite := get_parent() as Sprite2D
	return AutoColliderBaker.make_key(
		sprite.texture if sprite != null else null,
		sprite.region_enabled if sprite != null else false,
		sprite.region_rect if sprite != null else Rect2(),
		shape_mode,
		segments,
		inset_px,
		polygon_epsilon
	)


## Attaches one CollisionPolygon2D per baked polygon as a direct child of the
## nearest physics body, mapped from texture-pixel space into the body's local
## space. This _ready runs as part of the subtree entering the tree, while the
## body is still busy adding its own children; attaching deferred lets the
## body finish settling first (attaching next frame).
func _apply_baked_polygons() -> void:
	var sprite := get_parent() as Sprite2D
	if sprite == null:
		push_error("AutoCollider must be a child of a Sprite2D.")
		return
	if sprite.texture == null:
		push_error("AutoCollider: parent Sprite2D has no texture.")
		return

	var body := _nearest_body(sprite)
	if body == null:
		push_error("AutoCollider: no physics body found above the Sprite2D.")
		return

	var polygons := _cached_polygons(_settings_key())
	if polygons.is_empty():
		# Unbaked: fall back to the texture's bounding rect (no inset — the
		# same fallback the retired live-computation path used).
		polygons = AutoColliderBaker.bake_polygons(
			sprite.texture,
			sprite.region_enabled,
			sprite.region_rect,
			AutoColliderBaker.Mode.RECT,
			segments,
			0.0
		)
	polygons = _flip_polygons(polygons, sprite)

	# Map the sprite-local (texture-pixel) polygons into the body's local space
	# so the generated nodes can sit at identity under the body. This transform
	# absorbs the sprite's position, rotation and scale as well as any
	# intermediate ancestors.
	var sprite_to_body: Transform2D = (
		body.get_global_transform().affine_inverse() * sprite.get_global_transform()
	)

	_warn_if_body_shared(body)

	var colliders: Array[CollisionPolygon2D] = []
	for i in polygons.size():
		var collider := CollisionPolygon2D.new()
		# Instance id in the name: two AutoColliders under one body must not
		# fight over the same name (Godot would replace the conflicting name
		# with a dummy "@..." name and break the sweep/re-entry contract).
		var base_name := "%s_%d" % [COLLIDER_NAME, get_instance_id()]
		collider.name = base_name if i == 0 else "%s_%d" % [base_name, i + 1]
		var body_points := PackedVector2Array()
		for p in polygons[i]:
			body_points.append(sprite_to_body * p)
		collider.polygon = body_points
		colliders.append(collider)

	# Defer the swap as one step. This _ready runs while the body is busy adding
	# its own children (adding is rejected in that state), and sweeping old
	# polygons in the same deferred step as attaching frees their names first:
	# attaching while a same-named sibling still exists makes Godot discard the
	# set name for a dummy "@..." name, which would break both re-entry sweeps
	# and the generated names.
	_swap_polygons.call_deferred(body, colliders)


## One AutoCollider per body is the supported configuration: the re-entry
## sweep is prefix-based (COLLIDER_NAME), so a second AutoCollider under the
## same body would have its polygons removed whenever the first re-enters.
## Names are per-instance unique (see the naming above), but the sweep cannot
## be ownership-scoped without breaking re-entry after the old component was
## freed — so detect and warn instead.
func _warn_if_body_shared(body: CollisionObject2D) -> void:
	if _warned_shared_body:
		return
	# Only a sibling AutoCollider that resolves to THIS body is a real conflict:
	# each AutoCollider targets its own sprite's nearest body, so AutoColliders
	# on nested bodies (one body owning another) share no polygons and the
	# re-entry sweep never touches the other's colliders. Keep descending so a
	# nested-body AutoCollider is not mis-reported as sharing this body.
	var stack: Array[Node] = [body]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		for child in node.get_children():
			if child is AutoCollider and child != self and child._nearest_body(child) == body:
				_warned_shared_body = true
				push_warning(
					(
						"AutoCollider: body '%s' holds multiple AutoCollider nodes that resolve to the same body; a re-entry of one removes the other's generated polygons. Use one AutoCollider per body (or give each sprite its own body)."
						% body.name
					)
				)
				return
			stack.append(child)


## Removes every previously generated polygon (so re-entry is idempotent and
## the names are free), then attaches the freshly built colliders.
func _swap_polygons(body: CollisionObject2D, colliders: Array[CollisionPolygon2D]) -> void:
	for child in body.get_children():
		if String(child.name).begins_with(COLLIDER_NAME):
			body.remove_child(child)
			child.queue_free()
	for collider in colliders:
		body.add_child(collider)


## Nearest CollisionObject2D ancestor of `node` — the body the polygons must be
## a direct child of — or null if the sprite is not inside a body.
func _nearest_body(node: Node) -> CollisionObject2D:
	var current := node.get_parent()
	while current != null:
		if current is CollisionObject2D:
			return current as CollisionObject2D
		current = current.get_parent()
	return null


## Looks up the baked polygons for `key`. Never returns null; an empty Array
## means "not baked", which callers treat as the rect-fallback case (with a
## warning). Warnings fire once per key so mass spawns don't spam the console.
func _cached_polygons(key: String) -> Array:
	var cache := _get_cache()
	if cache != null and cache.has_polygons(key):
		return cache.get_polygons(key)
	if not _warned_keys.has(key):
		_warned_keys[key] = true
		push_warning(
			(
				"AutoCollider: no baked polygons for key '%s'. Falling back to a bounding rect; run Project -> Tools -> Rebake AutoCollider Polygons."
				% key
			)
		)
	return []


## Loads the shared cache once per session. Returns null (with a warning) when
## the file is missing or is not an AutoColliderCache; the caller falls back.
static func _get_cache() -> AutoColliderCache:
	if _cache != null:
		return _cache
	if _cache_load_attempted:
		return null
	_cache_load_attempted = true

	var cache_path := AutoColliderCache.get_cache_path()
	if not FileAccess.file_exists(cache_path):
		if not _warned_missing_cache:
			_warned_missing_cache = true
			push_warning(
				(
					"AutoCollider: cache file missing at %s. Enable the AutoCollider plugin and run Project -> Tools -> Rebake AutoCollider Polygons; falling back to bounding rects until then."
					% cache_path
				)
			)
		return null
	var loaded: Resource = load(cache_path)
	if loaded is AutoColliderCache:
		_cache = loaded
		return _cache
	if not _warned_missing_cache:
		_warned_missing_cache = true
		push_warning(
			(
				"AutoCollider: %s exists but is not an AutoColliderCache; falling back to bounding rects."
				% cache_path
			)
		)
	return null


## Test seam: forget the static cache and warn-once state so the next case
## starts clean.
static func clear_cached_cache() -> void:
	_cache = null
	_cache_load_attempted = false
	_warned_keys.clear()
