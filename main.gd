extends Node3D

# VR CITY - Godot 4.6

const GRID := 5
const CELL := 52.0
const ROAD := 12.0
const LIMIT := GRID * CELL * 0.5 + 26.0
const WALK_SPEED := 3.2
const SEAT_BASE := Vector3(-0.45, 0.4, 0.5)
const MAX_STEER := 1.2

const BUILDING_DIR := "res://assets/buildings"
const CAR_DIR := "res://assets/cars"
const NPC_DIR := "res://assets/NPCS"

const CAR_YAW := 0.0
const HANDLE_REACH := 0.25
const PULL_OPEN := 0.35
const DRAG_CLEAR := 1.0

var origin: XROrigin3D
var cam: XRCamera3D
var hands := {}
var aims := {}
var lasers := {}
var held := {"left": null, "right": null}
var grab_off := {"left": Transform3D.IDENTITY, "right": Transform3D.IDENTITY}
var hand_prev := {"left": Vector3.ZERO, "right": Vector3.ZERO}
var hand_vel := {"left": Vector3.ZERO, "right": Vector3.ZERO}
var fired := {"left": false, "right": false}
var wheel_grab := {}
var rects: Array[Rect2] = []
var peds: Array = []
var traffic: Array = []
var mats := {}

var car: Node3D
var wheel_pivot: Node3D
var wheel_mesh: Node3D
var gun: RigidBody3D

var in_car := false
var car_speed := 0.0
var steer := 0.0
var seat := Transform3D.IDENTITY
var turn_ready := true
var a_prev := false

var rng := RandomNumberGenerator.new()

var building_scenes: Array[PackedScene] = []
var car_scenes: Array[PackedScene] = []
var npc_scenes: Array[PackedScene] = []

# Cycle through every uploaded model before reusing one.
var building_deck: Array[PackedScene] = []
var car_deck: Array[PackedScene] = []
var npc_deck: Array[PackedScene] = []

var cars: Array = []
var jack := {}
var fleeing: Array = []


func _ready() -> void:
	rng.seed = 1234

	building_scenes = _load_models(BUILDING_DIR)
	car_scenes = _load_models(CAR_DIR)
	npc_scenes = _load_models(NPC_DIR)

	print("VR CITY: Loaded ", npc_scenes.size(), " NPC models.")

	_setup_xr()
	_setup_environment()
	_build_city()
	_build_player()
	_build_props()
	_build_peds()
	_build_traffic()


# --------------------------------------------------
# SETUP
# --------------------------------------------------

func _setup_xr() -> void:
	var xr := XRServer.find_interface("OpenXR")

	if xr == null:
		push_warning("OpenXR interface not found")
		return

	if not xr.is_initialized():
		xr.initialize()

	if xr.is_initialized():
		get_viewport().use_xr = true
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	else:
		push_warning("OpenXR failed to initialize")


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
	sun.rotation_degrees = Vector3(-50.0, 30.0, 0.0)
	sun.shadow_enabled = false
	add_child(sun)


func _mat(c: Color, unshaded := false) -> StandardMaterial3D:
	var key := c.to_html() + str(unshaded)

	if mats.has(key):
		return mats[key]

	var m := StandardMaterial3D.new()
	m.albedo_color = c

	if unshaded:
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED

	mats[key] = m
	return m


func _box(parent: Node, pos: Vector3, size: Vector3, mat: Material, collide := false) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()

	bm.size = size
	mi.mesh = bm
	mi.material_override = mat
	mi.position = pos

	parent.add_child(mi)

	if collide:
		var sb := StaticBody3D.new()
		var cs := CollisionShape3D.new()
		var bs := BoxShape3D.new()

		bs.size = size
		cs.shape = bs

		sb.add_child(cs)
		mi.add_child(sb)

	return mi


# --------------------------------------------------
# MODEL LOADING
# --------------------------------------------------

func _load_models(dir_path: String) -> Array[PackedScene]:
	var out: Array[PackedScene] = []

	var d := DirAccess.open(dir_path)

	if d == null:
		push_warning("Could not open model folder: " + dir_path)
		return out

	var seen := {}
	var files := Array(d.get_files())
	files.sort()

	for f in files:
		var fname: String = f.trim_suffix(".import").trim_suffix(".remap")

		if fname.begins_with("detail-"):
			continue

		if fname.get_extension().to_lower() == "glb" and not seen.has(fname):
			seen[fname] = true

			var res = load(dir_path + "/" + fname)

			if res is PackedScene:
				out.append(res)

	return out


func _collect_aabb(n: Node, xf: Transform3D, box: Array) -> void:
	var t := xf

	if n is Node3D:
		t = xf * (n as Node3D).transform

	if n is MeshInstance3D and (n as MeshInstance3D).mesh != null:
		var b: AABB = t * (n as MeshInstance3D).mesh.get_aabb()

		if box.is_empty():
			box.append(b)
		else:
			box[0] = box[0].merge(b)

	for c in n.get_children():
		_collect_aabb(c, t, box)


func _spawn_model(scene: PackedScene, parent: Node, pos: Vector3, fit: Vector2, yaw := 0.0) -> Node3D:
	var inst := scene.instantiate() as Node3D
	var holder := Node3D.new()

	holder.add_child(inst)
	inst.rotation.y = yaw

	var box: Array = []
	_collect_aabb(inst, Transform3D.IDENTITY, box)

	if not box.is_empty():
		var bb: AABB = box[0]

		var s := minf(
			fit.x / maxf(bb.size.x, 0.001),
			fit.y / maxf(bb.size.z, 0.001)
		)

		s = minf(s, 40.0 / maxf(bb.size.y, 0.001))

		inst.scale = Vector3.ONE * s

		var c := bb.get_center()
		inst.position = Vector3(
			-c.x * s,
			-bb.position.y * s,
			-c.z * s
		)

	holder.position = pos

	if parent != null:
		parent.add_child(holder)

	return holder


func _collider(pos: Vector3, size: Vector3) -> void:
	var sb := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var bs := BoxShape3D.new()

	bs.size = size
	cs.shape = bs

	sb.add_child(cs)
	sb.position = pos

	add_child(sb)


# --------------------------------------------------
# CITY
# --------------------------------------------------

func _build_city() -> void:
	_box(
		self,
		Vector3(0, -0.5, 0),
		Vector3(GRID * CELL + 400.0, 1.0, GRID * CELL + 400.0),
		_mat(Color(0.18, 0.18, 0.2)),
		true
	)

	var half := (GRID - 1) / 2.0

	var palette := [
		Color(0.75, 0.35, 0.3),
		Color(0.35, 0.5, 0.75),
		Color(0.8, 0.7, 0.4),
		Color(0.45, 0.7, 0.5),
		Color(0.7, 0.6, 0.75),
		Color(0.85, 0.85, 0.8)
	]

	for gx in GRID:
		for gz in GRID:
			var c := Vector3(
				(gx - half) * CELL,
				0.0,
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
					if i != skip:
						var h := rng.randf_range(8.0, 36.0)
						var col: Color = palette[rng.randi() % palette.size()]

						if building_scenes.is_empty():
							_box(
								self,
								c + Vector3(ox, h * 0.5, oz),
								Vector3(16.0, h, 16.0),
								_mat(col),
								true
							)
						else:
							_spawn_model(
								_next_model(building_scenes, building_deck),
								self,
								c + Vector3(ox, 0, oz),
								Vector2(16, 16),
								(rng.randi() % 4) * PI / 2.0
							)

							_collider(
								c + Vector3(ox, 10, oz),
								Vector3(16, 20, 16)
							)

						rects.append(
							Rect2(
								c.x + ox - 8.0,
								c.z + oz - 8.0,
								16.0,
								16.0
							)
						)

					i += 1

	var yellow := _mat(Color(0.9, 0.8, 0.2))

	for k in range(-1, GRID):
		var r := (k - half + 0.5) * CELL

		_box(self, Vector3(r, 0.03, 0), Vector3(0.3, 0.02, GRID * CELL + CELL), yellow)
		_box(self, Vector3(0, 0.03, r), Vector3(GRID * CELL + CELL, 0.02, 0.3), yellow)


# --------------------------------------------------
# CARS AND NPC MODELS
# --------------------------------------------------

func _next_model(source: Array[PackedScene], deck: Array[PackedScene]) -> PackedScene:
	if source.is_empty():
		return null
	if deck.is_empty():
		deck.append_array(source)
		deck.shuffle()
	return deck.pop_back()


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
	_box(n, Vector3(-0.45, 0.55, 0.55), Vector3(0.5, 0.3, 0.5), dark)
	_box(n, Vector3(0.45, 0.55, 0.55), Vector3(0.5, 0.3, 0.5), dark)

	for sx in [-0.95, 0.95]:
		for sz in [-1.3, 1.3]:
			var w := MeshInstance3D.new()
			var cm := CylinderMesh.new()

			cm.top_radius = 0.35
			cm.bottom_radius = 0.35
			cm.height = 0.3

			w.mesh = cm
			w.material_override = dark
			w.rotation_degrees = Vector3(0, 0, 90)
			w.position = Vector3(sx, 0.35, sz)

			n.add_child(w)

	return n


func _make_npc() -> Node3D:
	# Use a random uploaded NPC model.
	if not npc_scenes.is_empty():
		var chosen: PackedScene = _next_model(npc_scenes, npc_deck)

		return _spawn_model(
			chosen,
			null,
			Vector3.ZERO,
			Vector2(0.9, 0.9)
		)

	# Fallback character if no GLB models are found.
	var n := Node3D.new()

	var cm := CapsuleMesh.new()
	cm.radius = 0.25
	cm.height = 1.6

	var body := MeshInstance3D.new()
	body.mesh = cm
	body.material_override = _mat(Color.from_hsv(rng.randf(), 0.5, 0.8))
	body.position.y = 0.8

	n.add_child(body)

	var head := MeshInstance3D.new()
	var sm := SphereMesh.new()

	sm.radius = 0.14
	sm.height = 0.28

	head.mesh = sm
	head.material_override = _mat(Color(0.9, 0.75, 0.6))
	head.position.y = 1.72

	n.add_child(head)

	return n


func _add_driver(n: Node3D) -> Node3D:
	var d := _make_npc()

	d.position = Vector3(-0.45, 0.2, 0.5)
	d.scale = Vector3(1, 0.65, 1)

	n.add_child(d)

	return d


func _rig_car(n: Node3D) -> Dictionary:
	var handle := _box(
		n,
		Vector3(-0.97, 0.85, 0.4),
		Vector3(0.06, 0.05, 0.22),
		_mat(Color(0.95, 0.95, 0.95))
	)

	var hinge := Node3D.new()
	hinge.position = Vector3(-0.92, 0.7, -0.1)
	hinge.visible = false

	n.add_child(hinge)

	_box(
		hinge,
		Vector3(0, 0, 0.5),
		Vector3(0.05, 0.7, 1.0),
		_mat(Color(0.5, 0.55, 0.6))
	)

	return {
		"node": n,
		"driver": null,
		"open": false,
		"door": 0.0,
		"handle": handle,
		"hinge": hinge
	}


func _make_body(size: Vector3, mass: float, color: Color, with_mesh := true) -> RigidBody3D:
	var rb := RigidBody3D.new()
	rb.mass = mass

	var cs := CollisionShape3D.new()
	var bs := BoxShape3D.new()

	bs.size = size
	cs.shape = bs

	rb.add_child(cs)

	if with_mesh:
		var mi := MeshInstance3D.new()
		var bm := BoxMesh.new()

		bm.size = size
		mi.mesh = bm
		mi.material_override = _mat(color)

		rb.add_child(mi)

	rb.add_to_group("grab")

	return rb


# --------------------------------------------------
# PLAYER
# --------------------------------------------------

func _build_player() -> void:
	origin = XROrigin3D.new()
	add_child(origin)

	cam = XRCamera3D.new()
	origin.add_child(cam)

	for n in ["left", "right"]:
		var c := XRController3D.new()

		c.tracker = StringName("%s_hand" % n)
		origin.add_child(c)
		hands[n] = c

		_box(
			c,
			Vector3(0, 0, 0.02),
			Vector3(0.05, 0.04, 0.14),
			_mat(Color(0.9, 0.75, 0.6))
		)

		var a := XRNode3D.new()
		a.tracker = StringName("%s_hand" % n)
		a.pose = &"aim"

		origin.add_child(a)
		aims[n] = a

		var laser := _box(
			a,
			Vector3(0, 0, -2.0),
			Vector3(0.004, 0.004, 4.0),
			_mat(Color(1, 0.1, 0.1), true)
		)

		laser.visible = false
		lasers[n] = laser

	origin.global_position = Vector3(21.5, 0.0, 7.5)

	car = _make_car(Color(0.85, 0.1, 0.1))
	car.position = Vector3(21.9, 0.0, -3.0)

	add_child(car)

	cars.append(_rig_car(car))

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
	ring.material_override = _mat(Color(0.1, 0.1, 0.1))
	ring.rotation_degrees.x = 90.0

	wheel_mesh.add_child(ring)

	_box(wheel_mesh, Vector3.ZERO, Vector3(0.36, 0.03, 0.03), _mat(Color(0.1, 0.1, 0.1)))
	_box(wheel_mesh, Vector3(0, 0.19, 0), Vector3(0.05, 0.05, 0.05), _mat(Color(1, 0.8, 0.1)))


# --------------------------------------------------
# PROPS
# --------------------------------------------------

func _build_props() -> void:
	_box(
		self,
		Vector3(21.5, 0.45, 3.5),
		Vector3(1.2, 0.9, 0.8),
		_mat(Color(0.5, 0.35, 0.2)),
		true
	)

	gun = _make_body(
		Vector3(0.05, 0.16, 0.2),
		0.5,
		Color(0.1, 0.1, 0.1),
		false
	)

	var dark := _mat(Color(0.12, 0.12, 0.14))

	_box(gun, Vector3(0, 0.04, -0.02), Vector3(0.04, 0.05, 0.22), dark)
	_box(gun, Vector3(0, -0.04, 0.05), Vector3(0.035, 0.09, 0.04), dark)

	gun.position = Vector3(21.5, 1.0, 3.5)

	add_child(gun)

	for i in 8:
		var crate := _make_body(
			Vector3(0.4, 0.4, 0.4),
			2.0,
			Color(0.7, 0.5, 0.25)
		)

		crate.position = Vector3(
			20.6 + (i % 4) * 0.45,
			0.25 + floorf(i / 4.0) * 0.45,
			5.8
		)

		add_child(crate)

	var l := Label3D.new()

	l.text = "VR CITY\nLeft stick: walk   Right stick: turn\nGrip: pick things up\nPress A to get in a car\nRight trigger: gas   Left trigger: brake/reverse\nGrab the wheel with grip to steer"

	l.font_size = 40
	l.pixel_size = 0.004
	l.outline_size = 12
	l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	l.position = Vector3(21.5, 2.4, 3.5)

	add_child(l)


# --------------------------------------------------
# PEDESTRIANS
# --------------------------------------------------

func _build_peds() -> void:
	var half := (GRID - 1) / 2.0

	for i in 16:
		var c := Vector3(
			rng.randi_range(0, GRID - 1) - half,
			0.0,
			rng.randi_range(0, GRID - 1) - half
		) * CELL

		var corners := [
			Vector3(-19, 0, -19) + c,
			Vector3(19, 0, -19) + c,
			Vector3(19, 0, 19) + c,
			Vector3(-19, 0, 19) + c
		]

		# This now loads one of your uploaded NPC models.
		var n := _make_npc()

		var sb := StaticBody3D.new()
		sb.collision_layer = 2
		sb.set_meta("ped", i)

		var cs := CollisionShape3D.new()
		var cap := CapsuleShape3D.new()

		cap.radius = 0.3
		cap.height = 1.8

		cs.shape = cap
		cs.position.y = 0.9

		sb.add_child(cs)
		n.add_child(sb)

		var idx := rng.randi() % 4

		n.position = corners[idx]

		add_child(n)

		peds.append({
			"node": n,
			"corners": corners,
			"idx": (idx + 1) % 4,
			"step": 1 if rng.randf() < 0.5 else 3,
			"dead": false,
			"t": 0.0
		})


# --------------------------------------------------
# TRAFFIC
# --------------------------------------------------

func _build_traffic() -> void:
	var roads := [-130.0, -78.0, -26.0, 78.0, 130.0]

	for i in 8:
		var r: float = roads[rng.randi() % roads.size()]
		var along_z := i % 2 == 0
		var sgn := 1.0 if rng.randf() < 0.5 else -1.0

		var dir := Vector3(0, 0, sgn) if along_z else Vector3(sgn, 0, 0)
		var lane := dir.cross(Vector3.UP) * 2.5
		var s := rng.randf_range(-LIMIT, LIMIT)

		var n := _make_car(Color.from_hsv(rng.randf(), 0.6, 0.8))

		if along_z:
			n.position = Vector3(r, 0, s) + lane
		else:
			n.position = Vector3(s, 0, r) + lane

		n.rotation.y = atan2(-dir.x, -dir.z)

		add_child(n)

		var spd := rng.randf_range(6.0, 11.0)

		var info := _rig_car(n)
		info["dir"] = dir
		info["speed"] = spd
		info["cur"] = spd
		info["driver"] = _add_driver(n)

		traffic.append(info)
		cars.append(info)


# --------------------------------------------------
# GAME LOOP
# --------------------------------------------------

func _process(delta: float) -> void:
	_track_hands(delta)

	var a_now: bool = hands["right"].is_button_pressed("ax_button")

	if a_now and not a_prev:
		_toggle_car()

	a_prev = a_now

	if in_car:
		_drive(delta)
	else:
		_walk(delta)

	_update_grabs()
	_update_carjack(delta)
	_update_fleeing(delta)
	_update_gun()
	_update_peds(delta)
	_update_traffic(delta)


func _track_hands(delta: float) -> void:
	for n in ["left", "right"]:
		var p: Vector3 = hands[n].global_position
		var v: Vector3 = (p - hand_prev[n]) / maxf(delta, 0.0001)

		hand_vel[n] = hand_vel[n].lerp(v, 0.4)
		hand_prev[n] = p


func _blocked(p: Vector2, margin: float) -> bool:
	if absf(p.x) > LIMIT or absf(p.y) > LIMIT:
		return true

	for r in rects:
		if r.grow(margin).has_point(p):
			return true

	return false


func _walk(delta: float) -> void:
	var s: Vector2 = hands["left"].get_vector2("primary")

	if s.length() > 0.15:
		var b := cam.global_transform.basis

		var f := -b.z
		f.y = 0.0

		var r := b.x
		r.y = 0.0

		var d := (
			f.normalized() * s.y +
			r.normalized() * s.x
		) * WALK_SPEED * delta

		var h := cam.global_position
		var o := origin.global_position

		if not _blocked(Vector2(h.x + d.x, h.z), 0.4):
			o.x += d.x
			h.x += d.x

		if not _blocked(Vector2(h.x, h.z + d.z), 0.4):
			o.z += d.z

		origin.global_position = o

	var t: Vector2 = hands["right"].get_vector2("primary")

	if absf(t.x) > 0.7 and turn_ready:
		_snap_turn(-signf(t.x) * deg_to_rad(30.0))
		turn_ready = false
	elif absf(t.x) < 0.3:
		turn_ready = true


func _snap_turn(angle: float) -> void:
	var pivot := Vector3(
		cam.global_position.x,
		origin.global_position.y,
		cam.global_position.z
	)

	var rel := origin.global_position - pivot

	origin.global_position = pivot + rel.rotated(Vector3.UP, angle)
	origin.rotate_y(angle)


# --------------------------------------------------
# CAR CONTROLS
# --------------------------------------------------

func _toggle_car() -> void:
	if in_car:
		if absf(car_speed) > 4.0:
			return

		in_car = false
		wheel_grab.clear()

		origin.global_transform = car.global_transform * Transform3D(
			seat.basis,
			Vector3(seat.origin.x - 1.95, 0.0, seat.origin.z)
		)

		return

	var best: Dictionary = {}
	var bd := 4.5

	for info in cars:
		if info["driver"] != null:
			continue

		var d: float = (info["node"] as Node3D).global_position.distance_to(cam.global_position)

		if d < bd:
			bd = d
			best = info

	if best.is_empty():
		return

	best["door"] = 0.0
	best["open"] = false

	(best["hinge"] as Node3D).visible = false

	var n: Node3D = best["node"]

	if n != car:
		wheel_pivot.get_parent().remove_child(wheel_pivot)
		n.add_child(wheel_pivot)
		car = n

	var hy := cam.transform.basis.get_euler().y
	var sb := Basis(Vector3.UP, -hy)
	var hp := cam.position
	var off := sb * Vector3(hp.x, 0.0, hp.z)

	seat = Transform3D(sb, SEAT_BASE - off)

	in_car = true
	car_speed = 0.0


func _drive(delta: float) -> void:
	var thr: float = hands["right"].get_float("trigger")
	var brk: float = hands["left"].get_float("trigger")

	var gripping := false

	for n in ["left", "right"]:
		var c: XRController3D = hands[n]
		var rel := wheel_pivot.to_local(c.global_position)

		var near := Vector2(rel.x, rel.y).length() < 0.35 and absf(rel.z) < 0.2

		if c.get_float("grip") > 0.6 and (near or wheel_grab.has(n)):
			var ang := atan2(-rel.x, rel.y)

			if not wheel_grab.has(n):
				wheel_grab[n] = {"a0": ang, "s0": steer}

			var gb: Dictionary = wheel_grab[n]

			steer = clampf(
				gb["s0"] + wrapf(ang - gb["a0"], -PI, PI),
				-MAX_STEER,
				MAX_STEER
			)

			gripping = true
		else:
			wheel_grab.erase(n)

	if not gripping:
		var st: float = hands["left"].get_vector2("primary").x

		if absf(st) > 0.1:
			steer = move_toward(steer, -st * MAX_STEER, 4.0 * delta)
		else:
			steer = move_toward(steer, 0.0, 2.0 * delta)

	wheel_mesh.rotation.z = steer

	var accel := thr * 10.0

	if brk > 0.05:
		if car_speed > 0.3:
			accel -= brk * 18.0
		else:
			accel -= brk * 6.0

	car_speed += accel * delta
	car_speed -= car_speed * 0.15 * delta

	if thr < 0.05 and brk < 0.05:
		car_speed = move_toward(car_speed, 0.0, 3.0 * delta)

	car_speed = clampf(car_speed, -6.0, 28.0)

	car.rotate_y(car_speed * tan(steer * 0.4) / 2.6 * delta)

	var fwd := -car.global_transform.basis.z
	var np := car.global_position + fwd * car_speed * delta

	var fp := Vector2(np.x + fwd.x * 2.2, np.z + fwd.z * 2.2)
	var bp := Vector2(np.x - fwd.x * 2.2, np.z - fwd.z * 2.2)

	if _blocked(fp, 1.2) or _blocked(bp, 1.2):
		car_speed *= -0.3
	else:
		car.global_position = np

	origin.global_transform = car.global_transform * seat

	if car_speed > 4.0:
		for i in peds.size():
			var p: Dictionary = peds[i]

			if not p["dead"] and p["node"].global_position.distance_to(car.global_position) < 1.8:
				_hit_ped(i)


# --------------------------------------------------
# GRABBING
# --------------------------------------------------

func _update_grabs() -> void:
	for n in ["left", "right"]:
		var c: XRController3D = hands[n]
		var g := c.get_float("grip")
		var h = held[n]

		if h == null:
			if g > 0.7 and not wheel_grab.has(n):
				var best: RigidBody3D = null
				var bd := 0.3

				for o in get_tree().get_nodes_in_group("grab"):
					if o == held["left"] or o == held["right"]:
						continue

					var d := c.global_position.distance_to(o.global_position)

					if d < bd:
						bd = d
						best = o

				if best != null:
					held[n] = best
					best.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
					best.freeze = true

					if best == gun:
						grab_off[n] = Transform3D(
							Basis(Vector3.RIGHT, deg_to_rad(15.0)),
							Vector3.ZERO
						)
					else:
						grab_off[n] = c.global_transform.affine_inverse() * best.global_transform

					c.trigger_haptic_pulse("haptic", 0.0, 0.5, 0.08, 0.0)

		elif g < 0.4:
			_drop(n)
		else:
			h.global_transform = c.global_transform * grab_off[n]


func _drop(n: String) -> void:
	var h = held[n]

	if h == null:
		return

	h.freeze = false
	h.sleeping = false
	h.linear_velocity = hand_vel[n]

	held[n] = null


# --------------------------------------------------
# CAR DOORS
# --------------------------------------------------

func _set_door(info: Dictionary) -> void:
	var h: Node3D = info["hinge"]

	h.rotation.y = deg_to_rad(-70.0) * float(info["door"])
	h.visible = float(info["door"]) > 0.02


func _find_jack_target(p: Vector3) -> Dictionary:
	for info in cars:
		var node: Node3D = info["node"]

		if not info["open"]:
			if p.distance_to((info["handle"] as Node3D).global_position) < HANDLE_REACH:
				return {"info": info, "start": p, "stage": "door"}

		elif info["driver"] != null:
			if p.distance_to(node.to_global(Vector3(-0.45, 0.9, 0.5))) < 0.6:
				return {"info": info, "start": p, "stage": "driver"}

	return {}


func _cancel_jack(n: String) -> void:
	if jack.has(n):
		var j: Dictionary = jack[n]

		if not j.is_empty() and j["stage"] == "driver":
			var info: Dictionary = j["info"]

			if info["driver"] != null:
				(info["driver"] as Node3D).position = Vector3(-0.45, 0.2, 0.5)

		jack.erase(n)


func _update_carjack(delta: float) -> void:
	var pulling: Array = []

	for n in ["left", "right"]:
		var c: XRController3D = hands[n]

		if in_car or held[n] != null or c.get_float("grip") < 0.7:
			_cancel_jack(n)
			continue

		var p := c.global_position

		if not jack.has(n) or jack[n].is_empty():
			jack[n] = _find_jack_target(p)

		var j: Dictionary = jack[n]

		if j.is_empty() or j["stage"] == "wait":
			continue

		var info: Dictionary = j["info"]
		var node: Node3D = info["node"]

		if j["stage"] == "door":
			pulling.append(info)

			var out_dir := (
				node.global_transform.basis * Vector3(-1, 0, 0)
			).normalized()

			var pull: float = (p - j["start"]).dot(out_dir)

			info["door"] = clampf(pull / PULL_OPEN, 0.0, 1.0)

			_set_door(info)

			if info["door"] >= 1.0:
				info["open"] = true
				c.trigger_haptic_pulse("haptic", 0.0, 0.6, 0.12, 0.0)
				j["stage"] = "wait"

		elif j["stage"] == "driver":
			var d: Node3D = info["driver"]

			if d == null:
				j["stage"] = "wait"
				continue

			d.global_position = p + Vector3(0, -0.95, 0)

			if p.distance_to(node.to_global(Vector3(-0.45, 0.9, 0.5))) > DRAG_CLEAR:
				_eject_driver(info, hand_vel[n])
				c.trigger_haptic_pulse("haptic", 0.0, 1.0, 0.2, 0.0)
				j["stage"] = "wait"

	for info in cars:
		if not info["open"] and float(info["door"]) > 0.0 and not pulling.has(info):
			info["door"] = move_toward(float(info["door"]), 0.0, 2.0 * delta)
			_set_door(info)


func _eject_driver(info: Dictionary, vel: Vector3) -> void:
	var d: Node3D = info["driver"]

	info["driver"] = null
	traffic.erase(info)

	var gp := d.global_position

	var rb := RigidBody3D.new()
	rb.mass = 70.0
	rb.linear_damp = 0.2
	rb.angular_damp = 1.0

	var cs := CollisionShape3D.new()
	var cap := CapsuleShape3D.new()

	cap.radius = 0.3
	cap.height = 1.7
	cs.shape = cap

	rb.add_child(cs)

	d.get_parent().remove_child(d)

	d.scale = Vector3.ONE
	d.rotation = Vector3.ZERO
	d.position = Vector3(0, -0.85, 0)

	rb.add_child(d)
	rb.add_to_group("grab")

	add_child(rb)

	rb.global_position = gp + Vector3(0, 0.9, 0)
	rb.linear_velocity = vel

	fleeing.append({
		"node": rb,
		"t": 4.0,
		"run": 8.0
	})


func _update_fleeing(delta: float) -> void:
	for f in fleeing.duplicate():
		var rb: RigidBody3D = f["node"]

		if f["t"] > 0.0:
			f["t"] -= delta

			if f["t"] <= 0.0:
				for n in ["left", "right"]:
					if held[n] == rb:
						_drop(n)

				rb.remove_from_group("grab")

				var pos := rb.global_position

				rb.global_transform = Transform3D(
					Basis.IDENTITY,
					Vector3(pos.x, 1.0, pos.z)
				)

				rb.lock_rotation = true

			continue

		var away := rb.global_position - cam.global_position

		away.y = 0.0
		away = away.normalized()

		rb.sleeping = false

		rb.linear_velocity = Vector3(
			away.x * 4.0,
			rb.linear_velocity.y,
			away.z * 4.0
		)

		rb.rotation.y = atan2(-away.x, -away.z)

		f["run"] -= delta

		if f["run"] <= 0.0:
			rb.queue_free()
			fleeing.erase(f)


# --------------------------------------------------
# GUN AND PEDESTRIAN INTERACTIONS
# --------------------------------------------------

func _update_gun() -> void:
	for n in ["left", "right"]:
		var holding: bool = held[n] == gun and not in_car

		lasers[n].visible = holding

		if not holding:
			fired[n] = false
			continue

		var t: float = hands[n].get_float("trigger")

		if t > 0.8 and not fired[n]:
			fired[n] = true
			_fire(n)
		elif t < 0.3:
			fired[n] = false


func _fire(n: String) -> void:
	var aim: Node3D = aims[n]

	var from := aim.global_position
	var dir := -aim.global_transform.basis.z
	var to := from + dir * 80.0

	var q := PhysicsRayQueryParameters3D.create(from, to)
	q.exclude = [gun.get_rid()]

	var res := get_world_3d().direct_space_state.intersect_ray(q)

	var end := to

	if not res.is_empty():
		end = res["position"]

		var col: Object = res["collider"]

		if col.has_meta("ped"):
			_hit_ped(col.get_meta("ped"))
		elif col is RigidBody3D:
			col.apply_impulse(dir * 3.0, end - col.global_position)

	var dist := from.distance_to(end)

	var tracer := MeshInstance3D.new()
	var bm := BoxMesh.new()

	bm.size = Vector3(0.01, 0.01, dist)

	tracer.mesh = bm
	tracer.material_override = _mat(Color(1, 0.9, 0.3), true)

	add_child(tracer)

	tracer.global_transform = Transform3D(
		aim.global_transform.basis,
		from + dir * dist * 0.5
	)

	get_tree().create_timer(0.06).timeout.connect(tracer.queue_free)

	hands[n].trigger_haptic_pulse("haptic", 0.0, 1.0, 0.08, 0.0)


func _hit_ped(i: int) -> void:
	var p: Dictionary = peds[i]

	if p["dead"]:
		return

	p["dead"] = true
	p["t"] = 8.0

	var node: Node3D = p["node"]

	node.rotation.x = -PI / 2.0
	node.position.y = 0.25


func _update_peds(delta: float) -> void:
	for p in peds:
		var node: Node3D = p["node"]

		if p["dead"]:
			p["t"] -= delta

			if p["t"] <= 0.0:
				p["dead"] = false
				node.rotation.x = 0.0
				node.position = p["corners"][p["idx"]]

			continue

		var d: Vector3 = p["corners"][p["idx"]] - node.position
		d.y = 0.0

		if d.length() < 0.3:
			p["idx"] = (p["idx"] + p["step"]) % 4
		else:
			node.position += d.normalized() * 1.3 * delta
			node.rotation.y = atan2(-d.x, -d.z)


# --------------------------------------------------
# TRAFFIC UPDATE
# --------------------------------------------------

func _update_traffic(delta: float) -> void:
	var pp := cam.global_position

	for t in traffic:
		var node: Node3D = t["node"]
		var dir: Vector3 = t["dir"]

		var stop: bool = (
			t["open"] or
			(not in_car and node.global_position.distance_to(pp) < 6.0)
		)

		var target: float = 0.0 if stop else float(t["speed"])

		t["cur"] = move_toward(
			float(t["cur"]),
			target,
			(12.0 if stop else 4.0) * delta
		)

		node.position += dir * float(t["cur"]) * delta

		if node.position.dot(dir) > LIMIT:
			node.position -= dir * LIMIT * 2.0
