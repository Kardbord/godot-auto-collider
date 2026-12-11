@tool
class_name AutoColliderBaker
extends RefCounted

## AutoColliderBaker
##
## Pure-computation half of the AutoCollider system. Turns one sprite's
## collider settings (texture, region, inset, shape mode, segments, epsilon)
## into collision polygons in *texture-pixel space, centred on the sprite
## origin* — @tool so AutoCollider's editor preview and the bake plugin can
## call it in the editor. The same contract AutoCollider has always honoured,
## so the runtime component can map the result into body space with its live
## sprite-to-body transform.
##
## The pixel work runs entirely in engine code via the BitMap pipeline:
##   create_from_image_alpha -> grow_mask -> opaque_to_polygons
## (the same contour-tracing pipeline the TileSet editor uses). No per-pixel
## GDScript loops.
##
## Callers:
##   - the AutoCollider plugin (this addon): bakes every unique key
##     referenced by scenes into the shared cache resource
##     (auto_collider_cache.tres) whenever a scene is saved, or via
##     Project -> Tools -> Rebake AutoCollider Polygons.
##   - AutoCollider's editor preview: live-computes a key the cache does not
##     have yet, so previews are accurate before the first rebake.
##
## The runtime component (auto_collider.gd) never computes: it looks up its
## key in the cache and only maps/flips/attaches the baked polygons.

## Shape modes. Must stay in sync with AutoCollider's @export_enum labels
## ("RECT", "NGON", "ALPHA_HULL") and their order.
enum Mode {
	RECT,
	NGON,
	ALPHA_HULL,
}

## Alpha at or above which a pixel counts as solid for the mask. Edge case,
## accepted by design: BitMap counts pixels *equal to* the threshold as
## empty, whereas the retired hand-rolled scan counted them as solid.
const ALPHA_THRESHOLD := 8.0 / 255.0

## Default Ramer-Douglas-Peucker epsilon for contour simplification (vertex
## count vs. silhouette fidelity). RDP may simplify any feature away by up to
## `epsilon` px — empirically, 2.0 shaved a 4-px-wide cap off a dilated blob's
## bounding box, while 1.0 preserved the full silhouette with ~40% fewer
## vertices than no simplification. Keep at or below 1.0 for pixel-faithful
## colliders.
const DEFAULT_EPSILON := 1.0


## Stable cache key for one sprite's collider settings. Every shape-affecting
## input is part of the key, so an edited property is a cache miss (never
## stale data). Returns "" for textures without a res:// path: runtime-built
## textures cannot be baked.
static func make_key(
	texture: Texture2D,
	region_enabled: bool,
	region_rect: Rect2,
	mode: int,
	segments: int,
	inset_px: float,
	epsilon: float
) -> String:
	var texture_path := texture.resource_path if texture != null else ""
	if texture_path.is_empty():
		return ""
	var region_part := "-"
	if region_enabled:
		region_part = (
			"%d,%d,%d,%d"
			% [
				int(region_rect.position.x),
				int(region_rect.position.y),
				int(region_rect.size.x),
				int(region_rect.size.y),
			]
		)
	return (
		"v1|%s|%s|%d|%d|%s|%s"
		% [
			texture_path,
			region_part,
			mode,
			segments,
			String.num(inset_px, 4),
			String.num(epsilon, 4),
		]
	)


## Bake the polygons for one sprite's settings: an Array of PackedVector2Array,
## each in texture-pixel units centred on the sprite origin. Never returns
## empty — unreadable or fully transparent alpha falls back to the texture's
## bounding rect, exactly as AutoCollider always did.
static func bake_polygons(
	texture: Texture2D,
	region_enabled: bool,
	region_rect: Rect2,
	mode: int,
	segments: int,
	inset_px: float,
	epsilon: float = DEFAULT_EPSILON
) -> Array[PackedVector2Array]:
	var tex_size := Vector2(region_rect.size) if region_enabled else texture.get_size()
	match mode:
		Mode.NGON:
			# Inscribed ellipse: float-accurate geometric inset.
			return _with_geometric_inset(_ngon(tex_size, segments), inset_px)
		Mode.ALPHA_HULL:
			var polygons := _alpha_contours(
				texture, region_enabled, region_rect, tex_size, inset_px, epsilon
			)
			if not polygons.is_empty():
				return polygons
			# Unreadable/empty alpha falls through to the rect fallback.
		_:
			pass
	return _with_geometric_inset(_rect(tex_size), inset_px)


## The blob contours of the sprite's alpha mask. Multiple disjoint blobs yield
## multiple polygons; contours can be concave (marching squares), and
## `epsilon` controls RDP simplification. Inset is morphological and therefore
## integer-pixel: fractional insets round to the nearest whole pixel.
## Returns [] when the texture's pixels cannot be read.
static func _alpha_contours(
	texture: Texture2D,
	region_enabled: bool,
	region_rect: Rect2,
	tex_size: Vector2,
	inset_px: float,
	epsilon: float
) -> Array[PackedVector2Array]:
	var image := texture.get_image()
	if image == null:
		return []
	if image.is_compressed():
		image.decompress()
	if region_enabled:
		image = image.get_region(Rect2i(region_rect))

	var bitmap := BitMap.new()
	bitmap.create_from_image_alpha(image, ALPHA_THRESHOLD)
	if not is_zero_approx(inset_px):
		bitmap.grow_mask(roundi(inset_px), Rect2i(Vector2i(), bitmap.get_size()))

	var raw := bitmap.opaque_to_polygons(Rect2i(Vector2i(), bitmap.get_size()), epsilon)

	var polygons: Array[PackedVector2Array] = []
	var half := tex_size * 0.5
	for raw_poly: PackedVector2Array in raw:
		var centred := PackedVector2Array()
		for p in raw_poly:
			centred.append(p - half)
		polygons.append(centred)
	return polygons


## Inset (delta > 0 grows, < 0 shrinks) a convex polygon by a float pixel
## margin. Used for RECT and NGON, whose shapes have no bitmap to dilate.
static func _with_geometric_inset(
	points: PackedVector2Array, inset_px: float
) -> Array[PackedVector2Array]:
	var polygons: Array[PackedVector2Array] = []
	if is_zero_approx(inset_px):
		polygons.append(points)
		return polygons
	var offset: Array = Geometry2D.offset_polygon(points, inset_px)
	if offset.is_empty():
		push_warning("AutoColliderBaker: inset collapsed the polygon; leaving it un-inset.")
		polygons.append(points)
		return polygons
	polygons.append(offset[0] as PackedVector2Array)
	return polygons


## Sprite-local bounding rect of the texture footprint, centred on (0, 0).
static func _rect(tex_size: Vector2) -> PackedVector2Array:
	var half := tex_size * 0.5
	return PackedVector2Array(
		[
			Vector2(-half.x, -half.y),
			Vector2(-half.x, half.y),
			Vector2(half.x, half.y),
			Vector2(half.x, -half.y),
		]
	)


## Inscribed ellipse with `vertex_count` vertices.
static func _ngon(tex_size: Vector2, vertex_count: int) -> PackedVector2Array:
	var half := tex_size * 0.5
	var points := PackedVector2Array()
	for i in vertex_count:
		var angle := TAU * float(i) / float(vertex_count)
		points.append(Vector2(cos(angle) * half.x, sin(angle) * half.y))
	return points
