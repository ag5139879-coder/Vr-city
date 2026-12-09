extends Node3D

# ==========================================
# VR CITY - GODOT 4.6
# ==========================================

const GRID := 5
const CELL := 52.0
const ROAD := 12.0
const LIMIT := GRID * CELL * 0.5 + 26.0

const WALK_SPEED := 3.2
const MAX_STEER := 1.2
const CAR_YAW := PI

const SEAT_BASE := Vector3(-0.45, -0.45, 0.5)

const BUILDING_DIR := "res://assets/buildings"
const CAR_DIR := "res://assets/cars"
const NPC_DIR := "res://assets/NPCS"

const LOBBY_H := 6.0
const DECK_Y := 60.0
const TOWER_TOP := 92.0
const DOOR_HALF := 2.0
const CABIN_CENTER := Vector3(-6.5, 0.0, 0.0)
const LIFT_SPEED := 6.0

var origin: XROrigin3D
var cam: XRCamera3D

var hands := {}
var held := {"left": null, "right": null}
var hand_prev := {"left": Vector3.ZERO, "right": Vector3.ZERO}
var hand_vel := {"left": Vector3.ZERO, "right": Vector3.ZERO}

var mats := {}
var rects: Array[Rect2] = []

var building_scenes: Array[PackedScene] = []
var car_scenes: Array[PackedScene] = []
var npc_scenes: Array[PackedScene] = []

var building_deck: Array[PackedScene] = []
var car_deck: Array[PackedScene] = []
var npc_deck: Array[PackedScene] = []

var cars: Array = []
var traffic: Array = []
var peds: Array = []

var car: Node3D
var wheel_pivot: Node3D
var wheel_mesh: Node3D

var in_car := false
var car_speed := 0.0
var steer := 0.0
var seat := Transform3D.IDENTITY

var wheel_grab := {}
var door_grab := {}

var turn_ready := true
var a_prev := false

var rng := RandomNumberGenerator.new()

var lift_cabin: Node3D
var lift_door_node: Node3D
var lift_label: Label3D
var lift_state := 0
var lift_y := 0.0
var lift_door := 1.0


# ==========================================
# START
# ==========================================

func _ready() -> void:
	rng.seed = 1234

	building_scenes = _load_models(BUILDING_DIR)
	car_scenes = _load_models(CAR_DIR)
	npc_scenes = _load_models(NPC_DIR)

	print("Buildings: ", building_scenes.size())
	print("Cars: ", car_scenes.size())
	print("NPCs: ", npc_scenes.size())

	_setup_xr()
	_setup_environment()
	_build_city()
	_build_tower()
	_build_player()
	_build_peds()
	_build_traffic()

	print("VR CITY READY!")


# ==========================================
# XR
# ==========================================

func _setup_xr() -> void:
	var xr := XRServer.find_interface("OpenXR")

	if xr == null:
		push_warning("OpenXR not found")
		return

	if not xr.is_initialized():
		xr.initialize()

	if xr.is_initialized():
		get_viewport().use_xr = true
		DisplayServer.window_set_vsync_mode(
			DisplayServer.VSYNC_DISABLED
		)


func _setup_environment() -> void:
	var env := Environment.new()

	env.background_mode = Environment.BG_SKY

	var sky := Sky.new()
	sky.sky_material = ProceduralSkyMaterial.new()

	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY

	var we := WorldEnvironment.new()
	we.environment = env

	add_child(we)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, 30, 0)

	add_child(sun)


# ==========================================
# MATERIALS
# ==========================================

func _mat(c: Color) -> StandardMaterial3D:
	var key := c.to_html()

	if mats.has(key):
		return mats[key]

	var m := StandardMaterial3D.new()
	m.albedo_color = c

	mats[key] = m

	return m


func _box(
	parent: Node,
	pos: Vector3,
	size: Vector3,
	material: Material
) -> MeshInstance3D:

	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()

	bm.size = size

	mi.mesh = bm
	mi.material_override = material
	mi.position = pos

	parent.add_child(mi)

	return mi


# ==========================================
# MODEL LOADING
# ==========================================

func _load_models(path: String) -> Array[PackedScene]:
	var result: Array[PackedScene] = []

	var dir := DirAccess.open(path)

	if dir == null:
		push_warning("Missing folder: " + path)
		return result

	var files := Array(dir.get_files())
	files.sort()
	var seen := {}

	for file in files:
		# In an exported game the file names end in .remap or .import
		var filename: String = file.trim_suffix(".remap").trim_suffix(".import")

		if filename.get_extension().to_lower() != "glb":
			continue

		if seen.has(filename):
			continue
		seen[filename] = true

		var scene = load(path + "/" + filename)

		if scene is PackedScene:
			result.append(scene)

	return result


func _next_model(
	source: Array[PackedScene],
	deck: Array[PackedScene]
) -> PackedScene:

	if source.is_empty():
		return null

	if deck.is_empty():
		deck.append_array(source)
		deck.shuffle()

	return deck.pop_back()


func _collect_aabb(
	n: Node,
	xf: Transform3D,
	box: Array
) -> void:

	var t := xf

	if n is Node3D:
		t = xf * (n as Node3D).transform

	if n is MeshInstance3D:
		if n.mesh != null:
			var b: AABB = t * n.mesh.get_aabb()

			if box.is_empty():
				box.append(b)
			else:
				box[0] = box[0].merge(b)

	for child in n.get_children():
		_collect_aabb(child, t, box)


func _spawn_model(
	scene: PackedScene,
	parent: Node,
	pos: Vector3,
	fit: Vector2,
	yaw := 0.0,
	height := 0.0
) -> Node3D:

	var holder := Node3D.new()
	var inst := scene.instantiate() as Node3D

	holder.add_child(inst)

	inst.rotation.y = yaw

	var box: Array = []

	_collect_aabb(inst, Transform3D.IDENTITY, box)

	if not box.is_empty():
		var bb: AABB = box[0]

		var scale_factor := minf(
			fit.x / maxf(bb.size.x, 0.001),
			fit.y / maxf(bb.size.z, 0.001)
		)

		scale_factor = minf(
			scale_factor,
			40.0 / maxf(bb.size.y, 0.001)
		)

		if height > 0.0:
			scale_factor = height / maxf(bb.size.y, 0.001)

		inst.scale = Vector3.ONE * scale_factor

		var center := bb.get_center()

		inst.position = Vector3(
			-center.x * scale_factor,
			-bb.position.y * scale_factor,
			-center.z * scale_factor
		)

	holder.position = pos

	if parent != null:
		parent.add_child(holder)

	return holder


# ==========================================
# CITY
# ==========================================

func _build_city() -> void:

	_box(
		self,
		Vector3(0, -0.5, 0),
		Vector3(700, 1, 700),
		_mat(Color(0.18, 0.18, 0.2))
	)

	var half := (GRID - 1) / 2.0

	var palette := [
		Color(0.75, 0.35, 0.3),
		Color(0.35, 0.5, 0.75),
		Color(0.8, 0.7, 0.4),
		Color(0.45, 0.7, 0.5),
		Color(0.7, 0.6, 0.75)
	]

	for gx in GRID:
		for gz in GRID:

			var c := Vector3(
				(gx - half) * CELL,
				0,
				(gz - half) * CELL
			)

			_box(
				self,
				c + Vector3(0, 0.02, 0),
				Vector3(CELL - ROAD, 0.04, CELL - ROAD),
				_mat(Color(0.55, 0.55, 0.55))
			)

			var skip := rng.randi() % 4
			var i := 0

			for ox in [-10.0, 10.0]:
				for oz in [-10.0, 10.0]:

					if i != skip and not (gx == 2 and gz == 2):

						var h := rng.randf_range(8, 36)
						var color: Color = palette[
							rng.randi() % palette.size()
						]

						if building_scenes.is_empty():

							_box(
								self,
								c + Vector3(ox, h / 2, oz),
								Vector3(16, h, 16),
								_mat(color)
							)

						else:

							_spawn_model(
								_next_model(
									building_scenes,
									building_deck
								),
								self,
								c + Vector3(ox, 0, oz),
								Vector2(16, 16),
								rng.randf_range(0, TAU)
							)

						rects.append(
							Rect2(
								c.x + ox - 8,
								c.z + oz - 8,
								16,
								16
							)
						)

					i += 1


# ==========================================
# HERO TOWER (an original tower you can enter)
# Lobby on the ground floor, glass elevator up to a penthouse deck.
# ==========================================

func _st() -> SurfaceTool:

	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)

	return st


func _st_box(st: SurfaceTool, center: Vector3, size: Vector3) -> void:

	var bm := BoxMesh.new()
	bm.size = size

	st.append_from(bm, 0, Transform3D(Basis.IDENTITY, center))


func _st_mesh(st: SurfaceTool, mesh: Mesh, pos: Vector3) -> void:

	st.append_from(mesh, 0, Transform3D(Basis.IDENTITY, pos))


func _st_commit(parent: Node, st: SurfaceTool, material: Material) -> MeshInstance3D:

	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = material

	parent.add_child(mi)

	return mi


func _glass_mat() -> StandardMaterial3D:

	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.55, 0.8, 1.0, 0.3)
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.cull_mode = BaseMaterial3D.CULL_DISABLED

	return m


func _glow_mat(c: Color) -> StandardMaterial3D:

	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED

	return m


func _t_part(
	st: SurfaceTool,
	u: float,
	y: float,
	fixed: float,
	length: float,
	height: float,
	along_x: bool
) -> void:

	if along_x:
		_st_box(st, Vector3(u, y, fixed), Vector3(length, height, 0.4))
	else:
		_st_box(st, Vector3(fixed, y, u), Vector3(0.4, height, length))


func _t_wall(
	sw: SurfaceTool,
	sg: SurfaceTool,
	u0: float,
	u1: float,
	fixed: float,
	along_x: bool,
	y0: float,
	h: float
) -> void:

	var length := u1 - u0
	var mid := (u0 + u1) * 0.5

	# solid strip at the bottom and the top, windows in between
	_t_part(sw, mid, y0 + 0.5, fixed, length, 1.0, along_x)
	_t_part(sw, mid, y0 + h - 0.75, fixed, length, 1.5, along_x)

	var band := h - 2.5
	var n := maxi(1, int(length / 4.0))
	var pitch := length / n

	for k in n + 1:
		_t_part(sw, u0 + k * pitch, y0 + 1.0 + band / 2.0, fixed, 0.8, band, along_x)

	for k in n:
		_t_part(sg, u0 + (k + 0.5) * pitch, y0 + 1.0 + band / 2.0, fixed, pitch - 0.8, band, along_x)


func _tower_level(sw: SurfaceTool, sg: SurfaceTool, y0: float, has_door: bool) -> void:

	_t_wall(sw, sg, -10.0, 10.0, -9.8, true, y0, LOBBY_H)
	_t_wall(sw, sg, -10.0, 10.0, 9.8, true, y0, LOBBY_H)
	_t_wall(sw, sg, -10.0, 10.0, -9.8, false, y0, LOBBY_H)

	if has_door:
		_t_wall(sw, sg, -10.0, -DOOR_HALF, 9.8, false, y0, LOBBY_H)
		_t_wall(sw, sg, DOOR_HALF, 10.0, 9.8, false, y0, LOBBY_H)
		_t_part(sw, 0.0, y0 + 5.0, 9.8, DOOR_HALF * 2.0, 2.0, false)
	else:
		_t_wall(sw, sg, -10.0, 10.0, 9.8, false, y0, LOBBY_H)


func _tower_room(sd: SurfaceTool, sa: SurfaceTool, sl: SurfaceTool, sp: SurfaceTool, y0: float) -> void:

	# counter
	_st_box(sd, Vector3(-1.5, y0 + 0.55, -6.5), Vector3(7.0, 1.1, 1.2))
	_st_box(sl, Vector3(-1.5, y0 + 1.14, -6.5), Vector3(7.2, 0.06, 1.4))

	# sofas
	for sx in [4.0, -3.5]:
		_st_box(sa, Vector3(sx, y0 + 0.3, 7.2), Vector3(4.0, 0.6, 1.2))
		_st_box(sa, Vector3(sx, y0 + 0.95, 7.75), Vector3(4.0, 0.7, 0.25))

	# low table
	_st_box(sd, Vector3(4.0, y0 + 0.2, 3.5), Vector3(2.0, 0.4, 1.0))

	# plants in the corners
	var pot := CylinderMesh.new()
	pot.top_radius = 0.5
	pot.bottom_radius = 0.4
	pot.height = 0.8

	var leaf := SphereMesh.new()
	leaf.radius = 0.75
	leaf.height = 1.5

	for px in [-8.0, 8.0]:
		for pz in [-8.0, 8.0]:
			_st_mesh(sd, pot, Vector3(px, y0 + 0.4, pz))
			_st_mesh(sp, leaf, Vector3(px, y0 + 1.5, pz))

	# ceiling lights
	for lx in [-4.5, 4.5]:
		for lz in [-4.5, 4.5]:
			_st_box(sl, Vector3(lx, y0 + LOBBY_H - 0.05, lz), Vector3(3.0, 0.05, 3.0))


func _build_tower() -> void:

	var sw := _st()
	var sg := _st()
	var sf := _st()
	var sd := _st()
	var sa := _st()
	var sl := _st()
	var sc := _st()
	var sp := _st()
	var sk := _st()

	# lobby (ground floor) and penthouse deck
	_st_box(sf, Vector3(0, 0.02, 0), Vector3(20.0, 0.04, 20.0))
	_tower_level(sw, sg, 0.0, true)
	_tower_room(sd, sa, sl, sp, 0.0)

	var emblem := CylinderMesh.new()
	emblem.top_radius = 2.8
	emblem.bottom_radius = 2.8
	emblem.height = 0.02
	_st_mesh(sl, emblem, Vector3(0, 0.05, 0))

	_st_box(sk, Vector3(0, LOBBY_H + 0.2, 0), Vector3(20.0, 0.4, 20.0))

	_st_box(sf, Vector3(0, DECK_Y - 0.2, 0), Vector3(20.0, 0.4, 20.0))
	_tower_level(sw, sg, DECK_Y, false)
	_tower_room(sd, sa, sl, sp, DECK_Y)
	_st_box(sk, Vector3(0, DECK_Y + LOBBY_H + 0.2, 0), Vector3(20.0, 0.4, 20.0))

	# the solid tower body between lobby and penthouse, with glowing window bands
	_st_box(sc, Vector3(0, (LOBBY_H + 0.4 + DECK_Y - 0.4) / 2.0, 0), Vector3(19.6, DECK_Y - 0.4 - LOBBY_H - 0.4, 19.6))

	for k in 18:
		_st_box(sl, Vector3(0, 8.0 + k * 3.0, 0), Vector3(20.1, 0.7, 20.1))

	# upper tower and landing pad
	var crown_bottom := DECK_Y + LOBBY_H + 0.4
	var crown_top := TOWER_TOP - 2.0
	_st_box(sc, Vector3(0, (crown_bottom + crown_top) / 2.0, 0), Vector3(14.0, crown_top - crown_bottom, 14.0))

	for k in 8:
		_st_box(sl, Vector3(0, crown_bottom + 1.6 + k * 2.8, 0), Vector3(14.1, 0.5, 14.1))

	var pad := CylinderMesh.new()
	pad.top_radius = 8.0
	pad.bottom_radius = 8.0
	pad.height = 0.6
	_st_mesh(sd, pad, Vector3(0, TOWER_TOP - 1.7, 0))

	var ring := TorusMesh.new()
	ring.inner_radius = 6.2
	ring.outer_radius = 6.7
	_st_mesh(sl, ring, Vector3(0, TOWER_TOP - 1.35, 0))

	_st_box(sl, Vector3(0, TOWER_TOP + 1.5, 0), Vector3(0.3, 6.0, 0.3))

	_st_commit(self, sw, _mat(Color(0.22, 0.25, 0.3)))
	_st_commit(self, sf, _mat(Color(0.78, 0.78, 0.8)))
	_st_commit(self, sd, _mat(Color(0.12, 0.12, 0.14)))
	_st_commit(self, sa, _mat(Color(0.7, 0.15, 0.15)))
	_st_commit(self, sc, _mat(Color(0.1, 0.12, 0.16)))
	_st_commit(self, sp, _mat(Color(0.2, 0.55, 0.25)))
	_st_commit(self, sl, _glow_mat(Color(0.6, 0.9, 1.0)))
	_st_commit(self, sk, _glow_mat(Color(0.74, 0.77, 0.82)))
	_st_commit(self, sg, _glass_mat())

	# name above the entrance
	var sign_label := Label3D.new()
	sign_label.text = "HERO TOWER"
	sign_label.font_size = 96
	sign_label.pixel_size = 0.01
	sign_label.outline_size = 16
	sign_label.position = Vector3(10.3, 5.0, 0)
	sign_label.rotation_degrees = Vector3(0, 90, 0)
	add_child(sign_label)

	# walls (the entrance is open)
	rects.append(Rect2(-10.0, -10.0, 20.0, 0.4))
	rects.append(Rect2(-10.0, 9.6, 20.0, 0.4))
	rects.append(Rect2(-10.0, -10.0, 0.4, 20.0))
	rects.append(Rect2(9.6, -10.0, 0.4, 10.0 - DOOR_HALF))
	rects.append(Rect2(9.6, DOOR_HALF, 0.4, 10.0 - DOOR_HALF))

	# elevator cabin walls (the front faces the lobby)
	rects.append(Rect2(-8.0, -1.7, 3.0, 0.2))
	rects.append(Rect2(-8.0, 1.5, 3.0, 0.2))
	rects.append(Rect2(-8.2, -1.5, 0.2, 3.0))

	_build_lift()


func _build_lift() -> void:

	lift_cabin = Node3D.new()
	lift_cabin.position = CABIN_CENTER
	add_child(lift_cabin)

	var metal := _mat(Color(0.55, 0.57, 0.62))

	_box(lift_cabin, Vector3(0, -0.05, 0), Vector3(3.0, 0.1, 3.0), _mat(Color(0.3, 0.3, 0.34)))
	_box(lift_cabin, Vector3(-1.4, 1.5, 0), Vector3(0.2, 3.0, 3.0), metal)
	_box(lift_cabin, Vector3(0, 1.5, -1.4), Vector3(3.0, 3.0, 0.2), metal)
	_box(lift_cabin, Vector3(0, 1.5, 1.4), Vector3(3.0, 3.0, 0.2), metal)
	_box(lift_cabin, Vector3(0, 3.05, 0), Vector3(3.0, 0.1, 3.0), metal)
	_box(lift_cabin, Vector3(0, 2.97, 0), Vector3(1.6, 0.04, 1.6), _glow_mat(Color(1, 1, 0.9)))

	# door: slides up into the ceiling when open
	lift_door_node = Node3D.new()
	lift_door_node.position = Vector3(1.45, 3.0, 0)
	lift_cabin.add_child(lift_door_node)
	_box(lift_door_node, Vector3(0, -1.45, 0), Vector3(0.1, 2.9, 2.8), _mat(Color(0.7, 0.72, 0.78)))

	lift_label = Label3D.new()
	lift_label.font_size = 56
	lift_label.pixel_size = 0.005
	lift_label.outline_size = 10
	lift_label.position = Vector3(-1.27, 2.3, 0)
	lift_label.rotation_degrees = Vector3(0, 90, 0)
	lift_cabin.add_child(lift_label)

	_lift_set_label()


func _lift_set_label() -> void:

	if lift_state == 0:
		lift_label.text = "Press A\nPenthouse"
	elif lift_state == 2:
		lift_label.text = "Press A\nLobby"
	else:
		lift_label.text = "..."


func _lift_in_cabin() -> bool:

	var h := cam.global_position

	var close_xz := Vector2(h.x - CABIN_CENTER.x, h.z - CABIN_CENTER.z).length() < 1.2

	return close_xz and absf(origin.global_position.y - lift_y) < 0.6


# returns true when the A button press was used by the elevator
func _lift_press() -> bool:

	if not _lift_in_cabin():
		return false

	if lift_state == 0:
		lift_state = 1
		_lift_set_label()
		return true

	if lift_state == 2:
		lift_state = 3
		_lift_set_label()
		return true

	return false


func _update_lift(delta: float) -> void:

	var stopped := lift_state == 0 or lift_state == 2

	lift_door = move_toward(lift_door, 1.0 if stopped else 0.0, delta * 1.2)
	lift_door_node.scale.y = lerpf(1.0, 0.02, lift_door)

	if lift_door <= 0.02:

		if lift_state == 1:

			lift_y = minf(lift_y + LIFT_SPEED * delta, DECK_Y)

			if lift_y >= DECK_Y:
				lift_state = 2
				_lift_set_label()

		elif lift_state == 3:

			lift_y = maxf(lift_y - LIFT_SPEED * delta, 0.0)

			if lift_y <= 0.0:
				lift_state = 0
				_lift_set_label()

	lift_cabin.position.y = lift_y

	# the rider goes up and down with the cabin
	if lift_state == 1 or lift_state == 3 or _lift_in_cabin():
		if lift_door <= 0.02 or lift_state == 2 or lift_state == 0:
			var o := origin.global_position
			if absf(o.y - lift_y) < 3.0 or lift_state == 1 or lift_state == 3:
				o.y = lift_y
				origin.global_position = o


# ==========================================
# CARS
# ==========================================

func _make_car(color: Color) -> Node3D:

	if not car_scenes.is_empty():

		return _spawn_model(
			_next_model(car_scenes, car_deck),
			null,
			Vector3.ZERO,
			Vector2(1.8, 4.2),
			CAR_YAW
		)

	var n := Node3D.new()

	var body := _mat(color)
	var dark := _mat(Color(0.08, 0.08, 0.08))

	_box(n, Vector3(0, 0.35, 0), Vector3(1.8, 0.1, 4.2), body)

	_box(n, Vector3(-0.825, 0.6, 0), Vector3(0.15, 0.45, 4.2), body)
	_box(n, Vector3(0.825, 0.6, 0), Vector3(0.15, 0.45, 4.2), body)

	_box(n, Vector3(0, 0.6, -1.35), Vector3(1.8, 0.5, 1.5), body)
	_box(n, Vector3(0, 0.6, 1.8), Vector3(1.8, 0.5, 0.8), body)

	for sx in [-0.95, 0.95]:
		for sz in [-1.3, 1.3]:

			var w := MeshInstance3D.new()
			var cm := CylinderMesh.new()

			cm.top_radius = 0.35
			cm.bottom_radius = 0.35
			cm.height = 0.3

			w.mesh = cm
			w.material_override = dark
			w.rotation_degrees.z = 90
			w.position = Vector3(sx, 0.35, sz)

			n.add_child(w)

	return n


# ==========================================
# REALISTIC HINGED DOOR GEOMETRY
# ==========================================

func _make_door(
	parent: Node3D,
	side: float,
	color: Color
) -> Dictionary:

	var hinge := Node3D.new()

	hinge.position = Vector3(
		side * 0.88,
		0.7,
		-0.1
	)

	parent.add_child(hinge)

	# Door exterior
	_box(
		hinge,
		Vector3(side * 0.035, 0, 0.55),
		Vector3(0.08, 0.68, 1.1),
		_mat(color)
	)

	# Door window
	_box(
		hinge,
		Vector3(side * 0.035, 0.46, 0.55),
		Vector3(0.045, 0.27, 0.9),
		_mat(Color(0.12, 0.2, 0.28))
	)

	# Interior panel
	_box(
		hinge,
		Vector3(side * 0.085, -0.12, 0.55),
		Vector3(0.025, 0.3, 0.9),
		_mat(Color(0.12, 0.12, 0.14))
	)

	# Handle
	var handle := Node3D.new()

	handle.position = Vector3(
		side * 0.1,
		0.1,
		0.3
	)

	hinge.add_child(handle)

	_box(
		handle,
		Vector3.ZERO,
		Vector3(0.04, 0.045, 0.16),
		_mat(Color(0.85, 0.85, 0.85))
	)

	return {
		"hinge": hinge,
		"handle": handle,
		"side": side,
		"amount": 0.0,
		"open": false
	}


func _rig_car(n: Node3D) -> Dictionary:

	var color := Color(0.65, 0.12, 0.12)

	var left_door := _make_door(n, -1.0, color)
	var right_door := _make_door(n, 1.0, color)

	return {
		"node": n,
		"driver": null,
		"doors": [left_door, right_door]
	}


func _update_door_visual(door: Dictionary) -> void:

	var hinge: Node3D = door["hinge"]

	hinge.rotation.y = (
		-deg_to_rad(75)
		* float(door["amount"])
		* float(door["side"])
	)


# ==========================================
# NPC MODELS
# ==========================================

func _find_anim_player(n: Node) -> AnimationPlayer:
	return n.find_child("AnimationPlayer", true, false) as AnimationPlayer


func _anim_full_name(ap: AnimationPlayer, short: String) -> String:
	for a in ap.get_animation_list():
		var full := String(a)
		if full == short or full.ends_with("|" + short):
			return full
	return ""


func _play_loop(ap: AnimationPlayer, short: String, random_start: bool) -> void:
	var full := _anim_full_name(ap, short)
	if full == "":
		return
	var anim := ap.get_animation(full)
	anim.loop_mode = Animation.LOOP_LINEAR
	ap.play(full, 0.2)
	if random_start:
		ap.seek(rng.randf() * anim.length, true)


func _make_npc() -> Node3D:

	if not npc_scenes.is_empty():

		return _spawn_model(
			_next_model(npc_scenes, npc_deck),
			null,
			Vector3.ZERO,
			Vector2(100.0, 100.0),
			PI,
			1.75
		)

	var n := Node3D.new()

	var body := MeshInstance3D.new()
	var capsule := CapsuleMesh.new()

	capsule.radius = 0.25
	capsule.height = 1.6

	body.mesh = capsule
	body.material_override = _mat(Color(0.3, 0.5, 0.8))
	body.position.y = 0.8

	n.add_child(body)

	return n


# ==========================================
# PLAYER
# ==========================================

func _build_player() -> void:

	origin = XROrigin3D.new()
	add_child(origin)

	cam = XRCamera3D.new()
	origin.add_child(cam)

	for name in ["left", "right"]:

		var controller := XRController3D.new()

		controller.tracker = StringName(name + "_hand")

		origin.add_child(controller)

		hands[name] = controller

		_box(
			controller,
			Vector3(0, 0, 0.02),
			Vector3(0.05, 0.04, 0.14),
			_mat(Color(0.9, 0.75, 0.6))
		)

	origin.position = Vector3(21.5, 0, 7.5)

	car = _make_car(Color(0.85, 0.1, 0.1))
	car.position = Vector3(21.9, 0, -3)

	add_child(car)

	cars.append(_rig_car(car))

	# Steering wheel
	wheel_pivot = Node3D.new()

	wheel_pivot.position = Vector3(-0.45, 1.05, -0.1)
	wheel_pivot.rotation.x = -0.6

	car.add_child(wheel_pivot)

	wheel_mesh = Node3D.new()
	wheel_pivot.add_child(wheel_mesh)

	var tm := TorusMesh.new()

	tm.inner_radius = 0.16
	tm.outer_radius = 0.21

	var ring := MeshInstance3D.new()

	ring.mesh = tm
	ring.material_override = _mat(Color(0.08, 0.08, 0.08))
	ring.rotation_degrees.x = 90

	wheel_mesh.add_child(ring)

	_box(
		wheel_mesh,
		Vector3.ZERO,
		Vector3(0.36, 0.03, 0.03),
		_mat(Color(0.1, 0.1, 0.1))
	)

	_box(
		wheel_mesh,
		Vector3(0, 0.19, 0),
		Vector3(0.05, 0.05, 0.05),
		_mat(Color(1, 0.8, 0.1))
	)


# ==========================================
# PEDESTRIANS
# ==========================================

func _build_peds() -> void:

	var half := (GRID - 1) / 2.0

	for i in 16:

		var c := Vector3(
			rng.randi_range(0, GRID - 1) - half,
			0,
			rng.randi_range(0, GRID - 1) - half
		) * CELL

		var corners := [
			Vector3(-19, 0, -19) + c,
			Vector3(19, 0, -19) + c,
			Vector3(19, 0, 19) + c,
			Vector3(-19, 0, 19) + c
		]

		var n := _make_npc()

		var idx := rng.randi() % 4

		n.position = corners[idx]

		add_child(n)

		var ap := _find_anim_player(n)

		if ap != null:
			_play_loop(ap, "Walk", true)

		peds.append({
			"node": n,
			"anim": ap,
			"wait": 0.0,
			"corners": corners,
			"idx": (idx + 1) % 4,
			"dead": false,
			"step": 1 if rng.randf() < 0.5 else 3
		})


func _update_peds(delta: float) -> void:

	var head := cam.global_position

	for p in peds:

		var n: Node3D = p["node"]
		var ap: AnimationPlayer = p["anim"]

		# far away people are hidden and their animation is paused (saves speed)
		var near := n.global_position.distance_to(head) < 70.0

		if n.visible != near:
			n.visible = near
			if ap != null:
				ap.active = near

		if float(p["wait"]) > 0.0:

			p["wait"] = float(p["wait"]) - delta

			if float(p["wait"]) <= 0.0 and ap != null:
				_play_loop(ap, "Walk", false)

			continue

		var target: Vector3 = p["corners"][p["idx"]]

		var d := target - n.position
		d.y = 0

		if d.length() < 0.3:

			p["idx"] = (
				int(p["idx"]) + int(p["step"])
			) % 4

			# sometimes stop and stand around for a few seconds
			if rng.randf() < 0.35:
				p["wait"] = rng.randf_range(2.0, 5.0)

				if ap != null:
					if _anim_full_name(ap, "Idle_Neutral") != "":
						_play_loop(ap, "Idle_Neutral", true)
					else:
						_play_loop(ap, "Idle", true)

		else:

			n.position += d.normalized() * 1.3 * delta

			n.rotation.y = atan2(-d.x, -d.z)


# ==========================================
# TRAFFIC
# ==========================================

func _build_traffic() -> void:

	var roads := [-130.0, -78.0, -26.0, 78.0, 130.0]

	for i in 8:

		var r: float = roads[rng.randi() % roads.size()]

		var along_z := i % 2 == 0

		var sign := 1.0 if rng.randf() < 0.5 else -1.0

		var dir := (
			Vector3(0, 0, sign)
			if along_z
			else Vector3(sign, 0, 0)
		)

		var lane := dir.cross(Vector3.UP) * 2.5

		var s := rng.randf_range(-LIMIT, LIMIT)

		var n := _make_car(
			Color.from_hsv(rng.randf(), 0.6, 0.8)
		)

		if along_z:
			n.position = Vector3(r, 0, s) + lane
		else:
			n.position = Vector3(s, 0, r) + lane

		# The car node faces the direction of travel.
		n.rotation.y = atan2(-dir.x, -dir.z)

		add_child(n)

		var info := _rig_car(n)

		info["dir"] = dir
		info["speed"] = rng.randf_range(6, 11)
		info["cur"] = info["speed"]

		traffic.append(info)


func _update_traffic(delta: float) -> void:

	for t in traffic:

		var n: Node3D = t["node"]
		var dir: Vector3 = t["dir"]

		var stop := (
			not in_car
			and n.global_position.distance_to(cam.global_position) < 6
		)

		var target := 0.0 if stop else float(t["speed"])

		t["cur"] = move_toward(
			float(t["cur"]),
			target,
			12.0 * delta
		)

		n.position += dir * float(t["cur"]) * delta

		if n.position.dot(dir) > LIMIT:
			n.position -= dir * LIMIT * 2.0


# ==========================================
# CAR ENTRY AND EXIT
# ==========================================

func _toggle_car() -> void:

	if in_car:

		if absf(car_speed) > 4:
			return

		in_car = false
		wheel_grab.clear()
		door_grab.clear()

		origin.global_transform = Transform3D(
			car.global_transform.basis,
			car.global_position + car.global_transform.basis * Vector3(-1.95, 0, 0.5)
		)

		return

	var best: Dictionary = {}
	var best_distance := 4.5

	for info in cars:

		if info["driver"] != null:
			continue

		var n: Node3D = info["node"]

		var d := n.global_position.distance_to(
			cam.global_position
		)

		if d < best_distance:

			best_distance = d
			best = info

	if best.is_empty():
		return

	car = best["node"]

	# Move steering wheel to the selected car.
	if wheel_pivot.get_parent() != car:

		wheel_pivot.get_parent().remove_child(wheel_pivot)
		car.add_child(wheel_pivot)

	# Keep the headset horizontally aligned with the seat.
	var hp := cam.position

	seat = Transform3D(
		Basis.IDENTITY,
		SEAT_BASE - Vector3(hp.x, 0, hp.z)
	)

	in_car = true
	car_speed = 0


# ==========================================
# DRIVING
# ==========================================

func _drive(delta: float) -> void:

	var throttle: float = hands["right"].get_float("trigger")
	var brake: float = hands["left"].get_float("trigger")

	var gripping := false

	for name in ["left", "right"]:

		var c: XRController3D = hands[name]

		var rel := wheel_pivot.to_local(c.global_position)

		var near := (
			Vector2(rel.x, rel.y).length() < 0.35
			and absf(rel.z) < 0.2
		)

		if c.get_float("grip") > 0.6 and (
			near or wheel_grab.has(name)
		):

			var angle := atan2(-rel.x, rel.y)

			if not wheel_grab.has(name):

				wheel_grab[name] = {
					"a0": angle,
					"s0": steer
				}

			var g: Dictionary = wheel_grab[name]

			steer = clampf(
				float(g["s0"]) + wrapf(
					angle - float(g["a0"]),
					-PI,
					PI
				),
				-MAX_STEER,
				MAX_STEER
			)

			gripping = true

		else:

			wheel_grab.erase(name)

	if not gripping:

		var st: float = hands["left"].get_vector2("primary").x

		if absf(st) > 0.1:
			steer = move_toward(
				steer,
				-st * MAX_STEER,
				4 * delta
			)
		else:
			steer = move_toward(
				steer,
				0,
				2 * delta
			)

	wheel_mesh.rotation.z = steer

	var acceleration := throttle * 10.0

	if brake > 0.05:

		if car_speed > 0.3:
			acceleration -= brake * 18
		else:
			acceleration -= brake * 6

	car_speed += acceleration * delta

	car_speed -= car_speed * 0.15 * delta

	if throttle < 0.05 and brake < 0.05:
		car_speed = move_toward(
			car_speed,
			0,
			3 * delta
		)

	car_speed = clampf(car_speed, -6, 28)

	car.rotate_y(
		car_speed * tan(steer * 0.4) / 2.6 * delta
	)

	# IMPORTANT:
	# The model is rotated inside its holder.
	# The vehicle itself still drives along -Z.

	var forward := -car.global_transform.basis.z

	var new_position := (
		car.global_position
		+ forward * car_speed * delta
	)

	car.global_position = new_position

	origin.global_transform = car.global_transform * seat


# ==========================================
# WORKING DOOR INTERACTION
# ==========================================

func _update_doors(delta: float) -> void:

	for name in ["left", "right"]:

		var c: XRController3D = hands[name]

		if in_car or held[name] != null:

			door_grab.erase(name)
			continue

		if c.get_float("grip") < 0.7:

			door_grab.erase(name)
			continue

		if not door_grab.has(name):

			var best_door: Dictionary = {}
			var best_distance := 0.3

			for info in cars:

				for door in info["doors"]:

					var handle: Node3D = door["handle"]

					var d := c.global_position.distance_to(
						handle.global_position
					)

					if d < best_distance:

						best_distance = d

						best_door = {
							"door": door,
							"start": c.global_position
						}

			if not best_door.is_empty():
				door_grab[name] = best_door

		if not door_grab.has(name):
			continue

		var g: Dictionary = door_grab[name]
		var door: Dictionary = g["door"]

		var hinge: Node3D = door["hinge"]

		var outward := (
			hinge.global_transform.basis
			* Vector3(float(door["side"]), 0, 0)
		).normalized()

		var movement: float = (
			c.global_position - g["start"]
		).dot(outward)

		door["amount"] = clampf(
			movement / 0.4,
			0,
			1
		)

		_update_door_visual(door)

	for info in cars:

		for door in info["doors"]:

			var being_grabbed := false

			for name in ["left", "right"]:

				if door_grab.has(name):
					if door_grab[name]["door"] == door:
						being_grabbed = true

			if not being_grabbed:

				door["amount"] = move_toward(
					float(door["amount"]),
					0,
					2.0 * delta
				)

				_update_door_visual(door)


# ==========================================
# GRABBABLE OBJECTS
# ==========================================

func _make_grab_object() -> RigidBody3D:

	var rb := RigidBody3D.new()

	rb.mass = 1.0
	rb.add_to_group("grab")

	var cs := CollisionShape3D.new()
	var shape := BoxShape3D.new()

	shape.size = Vector3(0.4, 0.4, 0.4)

	cs.shape = shape

	rb.add_child(cs)

	var mesh := MeshInstance3D.new()
	var bm := BoxMesh.new()

	bm.size = Vector3(0.4, 0.4, 0.4)

	mesh.mesh = bm
	mesh.material_override = _mat(Color(0.7, 0.5, 0.25))

	rb.add_child(mesh)

	return rb


func _update_grabs() -> void:

	for name in ["left", "right"]:

		var c: XRController3D = hands[name]

		var grip := c.get_float("grip")

		if held[name] == null:

			if grip > 0.7:

				var best: RigidBody3D = null
				var best_distance := 0.3

				for obj in get_tree().get_nodes_in_group("grab"):

					if obj == held["left"]:
						continue

					if obj == held["right"]:
						continue

					var d := c.global_position.distance_to(
						obj.global_position
					)

					if d < best_distance:

						best_distance = d
						best = obj

				if best != null:

					held[name] = best
					best.freeze = true

		elif grip < 0.4:

			var obj: RigidBody3D = held[name]

			obj.freeze = false
			obj.linear_velocity = hand_vel[name]

			held[name] = null

		else:

			var obj: RigidBody3D = held[name]

			obj.global_position = c.global_position


# ==========================================
# MOVEMENT
# ==========================================

func _blocked(p: Vector2, margin: float) -> bool:

	if absf(p.x) > LIMIT or absf(p.y) > LIMIT:
		return true

	# upstairs the open entrance below has no floor, so it is closed off
	if origin != null and origin.global_position.y > 3.0:
		if Rect2(9.6, -DOOR_HALF, 0.4, DOOR_HALF * 2.0).grow(margin).has_point(p):
			return true

	for r in rects:

		if r.grow(margin).has_point(p):
			return true

	return false


func _walk(delta: float) -> void:

	var movement: Vector2 = hands["left"].get_vector2("primary")

	if movement.length() > 0.15:

		var basis := cam.global_transform.basis

		var forward := -basis.z
		forward.y = 0

		var right := basis.x
		right.y = 0

		var direction := (
			forward.normalized() * movement.y
			+ right.normalized() * movement.x
		)

		var offset := direction * WALK_SPEED * delta

		var p := origin.global_position

		if not _blocked(
			Vector2(p.x + offset.x, p.z),
			0.4
		):
			p.x += offset.x

		if not _blocked(
			Vector2(p.x, p.z + offset.z),
			0.4
		):
			p.z += offset.z

		origin.global_position = p

	var turn: Vector2 = hands["right"].get_vector2("primary")

	if absf(turn.x) > 0.7 and turn_ready:

		origin.rotate_y(
			-signf(turn.x) * deg_to_rad(30)
		)

		turn_ready = false

	elif absf(turn.x) < 0.3:

		turn_ready = true


# ==========================================
# MAIN LOOP
# ==========================================

func _process(delta: float) -> void:

	for name in ["left", "right"]:

		var p: Vector3 = hands[name].global_position

		hand_vel[name] = (
			p - hand_prev[name]
		) / maxf(delta, 0.0001)

		hand_prev[name] = p

	var a_now: bool = hands["right"].is_button_pressed("ax_button")

	if a_now and not a_prev:
		if not _lift_press():
			_toggle_car()

	a_prev = a_now

	if in_car:
		_drive(delta)
	elif lift_state != 1 and lift_state != 3:
		_walk(delta)

	_update_lift(delta)
	_update_doors(delta)
	_update_grabs()

	_update_peds(delta)
	_update_traffic(delta)
