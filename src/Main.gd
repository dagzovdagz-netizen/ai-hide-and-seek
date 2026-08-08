extends Node3D

enum Phase { HIDING, SEEKING }

const ARENA_SIZE := Vector2(24, 24)
const WALL_HEIGHT := 2.2
const WALL_THICKNESS := 0.6
const HIDING_TIME := 12.0
const SEEKING_TIME := 45.0
const CATCH_DISTANCE := 1.0 # doivent quasiment se toucher, plus une simple ligne de vue
const SEEKER_PEN_POS := Vector3(0, 0.6, 9.5)

const MAZE_WALLS := [
	{"pos": Vector3(-5, 0, -3), "size": Vector3(5, WALL_HEIGHT, 0.5)},
	{"pos": Vector3(5, 0, 1), "size": Vector3(0.5, WALL_HEIGHT, 7)},
	{"pos": Vector3(-3, 0, 6), "size": Vector3(6, WALL_HEIGHT, 0.5)},
	{"pos": Vector3(6, 0, -6), "size": Vector3(0.5, WALL_HEIGHT, 5)},
	{"pos": Vector3(-8, 0, 1), "size": Vector3(0.5, WALL_HEIGHT, 5)},
]

const DEFAULT_CRATE_SPAWNS := [
	Vector3(-8, 0.5, -8), Vector3(8, 0.5, -8), Vector3(-8, 0.5, 8),
	Vector3(2, 0.5, -2), Vector3(-2, 0.5, 4), Vector3(9, 0.5, 5),
]

const PROP_CRATE := "crate"
const PROP_WALL := "wall"
const PROP_LADDER := "ladder"

const CATCH_GRACE_PERIOD := 0.5 # évite toute capture le premier instant de la recherche
const PROGRESS_SAVE_PATH := "user://progress.cfg"
const LAYOUT_SAVE_PATH := "user://arena_layout.json"

var arena_size: Vector2 = ARENA_SIZE
var phase: int = Phase.HIDING
var phase_timer: float = HIDING_TIME
var seeking_elapsed: float = 0.0
var hider: Node = null
var seeker: Node = null
var score_hider := 0
var score_seeker := 0
var cycle_count: int = 0

var props: Array = [] # [{node, type, initial_pos, initial_rot}]

var camera: Camera3D
var sync: Sync = null
var status_label: Label
var phase_label: Label
var timer_label: Label
var score_label: Label
var cycle_label: Label
var speed_status_label: Label
var last_training_speed: float = 1.0

var editor_mode: bool = false
var editor_selected_type: String = PROP_CRATE
var editor_remove_mode: bool = false
var editor_panel: Control
var editor_hint_label: Label

func _ready() -> void:
	randomize()
	# sans ce verrou, Godot plafonne la physique a 8 pas par frame rendue
	# (480 pas/s a 60 fps) : x4+ etait donc impossible, x16/x32 ralentissaient
	Engine.max_physics_steps_per_frame = 256
	_load_progress()
	_build_environment()
	_build_arena()
	_build_props()
	_build_ui()
	_build_music()
	_spawn_agents()
	_build_sync()
	_start_phase(Phase.HIDING)

func _build_music() -> void:
	var music := MusicPlayer.new()
	music.name = "MusicPlayer"
	add_child(music)

func _load_progress() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(PROGRESS_SAVE_PATH) == OK:
		cycle_count = cfg.get_value("progress", "cycle_count", 0)
		score_hider = cfg.get_value("progress", "score_hider", 0)
		score_seeker = cfg.get_value("progress", "score_seeker", 0)

func _save_progress() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("progress", "cycle_count", cycle_count)
	cfg.set_value("progress", "score_hider", score_hider)
	cfg.set_value("progress", "score_seeker", score_seeker)
	cfg.save(PROGRESS_SAVE_PATH)

func _process(delta: float) -> void:
	# indicateur de connexion : si le serveur Python n'est pas la, les agents
	# restent immobiles (mode humain) — autant que ce soit visible
	if sync != null and speed_status_label != null:
		if sync.connected and speed_status_label.text == "NO SERVER":
			speed_status_label.text = "%dx" % int(last_training_speed)
		elif not sync.connected and speed_status_label.text != "NO SERVER":
			speed_status_label.text = "NO SERVER"
	_update_camera()
	_update_status()

	if editor_mode:
		return

	match phase:
		Phase.HIDING:
			phase_timer -= delta
			if phase_timer <= 0.0:
				_start_phase(Phase.SEEKING)
		Phase.SEEKING:
			phase_timer -= delta
			seeking_elapsed += delta
			if _check_catch():
				_finish_round(true)
			elif phase_timer <= 0.0:
				_finish_round(false)

	timer_label.text = "Time: %d s" % int(max(ceil(phase_timer), 0.0))

func _unhandled_input(event: InputEvent) -> void:
	if not editor_mode:
		return
	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
			_handle_editor_click(mb.position)

func _update_status() -> void:
	if sync == null or status_label == null:
		return
	if sync.connected:
		status_label.text = "✅ Connected to Python training — the AIs are learning live."
	else:
		status_label.text = "⚠ Not connected to Python — fallback AI active (run train.py, then restart the game)."

func is_seeking_phase() -> bool:
	return phase == Phase.SEEKING

func phase_total_time() -> float:
	return SEEKING_TIME if phase == Phase.SEEKING else HIDING_TIME

func has_line_of_sight(from_agent: Node3D, to_agent: Node3D) -> bool:
	var space_state := get_world_3d().direct_space_state
	var from_pos: Vector3 = from_agent.global_position + Vector3(0, 0.6, 0)
	var to_pos: Vector3 = to_agent.global_position + Vector3(0, 0.6, 0)
	var query := PhysicsRayQueryParameters3D.create(from_pos, to_pos)
	query.exclude = [from_agent.get_rid(), to_agent.get_rid()]
	var result := space_state.intersect_ray(query)
	return result.is_empty()

func get_nearest_climbable(from_pos: Vector3) -> Node3D:
	var nearest: Node3D = null
	var nearest_dist := INF
	for node in get_tree().get_nodes_in_group("climbable"):
		if not is_instance_valid(node):
			continue
		var node3d: Node3D = node
		var d: float = from_pos.distance_to(node3d.global_position)
		if d < nearest_dist:
			nearest_dist = d
			nearest = node3d
	return nearest

func get_nearest_grabbable(from_pos: Vector3) -> Node3D:
	var nearest: Node3D = null
	var nearest_dist := INF
	for node in get_tree().get_nodes_in_group("grabbable"):
		if not is_instance_valid(node) or node.get_meta("carried", false):
			continue
		var node3d: Node3D = node
		var d: float = from_pos.distance_to(node3d.global_position)
		if d < nearest_dist:
			nearest_dist = d
			nearest = node3d
	return nearest

func _build_environment() -> void:
	var env := WorldEnvironment.new()
	var environment := Environment.new()
	environment.background_mode = Environment.BG_COLOR
	environment.background_color = Color(0.55, 0.75, 0.95)
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color(0.65, 0.68, 0.72)
	environment.ambient_light_energy = 1.0
	env.environment = environment
	add_child(env)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, -30, 0)
	sun.light_color = Color(1.0, 0.96, 0.88)
	sun.light_energy = 1.3
	add_child(sun)

func _make_mesh(mesh_res: Mesh, color: Color, unshaded: bool = false) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh_res
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	if unshaded:
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mi.material_override = mat
	return mi

func _make_box(size: Vector3, color: Color, unshaded: bool = false) -> MeshInstance3D:
	var box := BoxMesh.new()
	box.size = size
	return _make_mesh(box, color, unshaded)

func _add_wall(center: Vector3, size: Vector3, color: Color = Color(0.75, 0.7, 0.6)) -> void:
	var wall := StaticBody3D.new()
	wall.position = center
	var shape := BoxShape3D.new()
	shape.size = size
	var col := CollisionShape3D.new()
	col.shape = shape
	wall.add_child(col)
	wall.add_child(_make_box(size, color))
	add_child(wall)

func _build_arena() -> void:
	var half := ARENA_SIZE / 2.0
	var t := WALL_THICKNESS
	var wy := WALL_HEIGHT / 2.0

	var ground := StaticBody3D.new()
	ground.position = Vector3(0, -0.5, 0)
	var shape := BoxShape3D.new()
	shape.size = Vector3(ARENA_SIZE.x, 1.0, ARENA_SIZE.y)
	var col := CollisionShape3D.new()
	col.shape = shape
	ground.add_child(col)
	ground.add_child(_make_box(shape.size, Color(0.42, 0.58, 0.34)))
	add_child(ground)

	_add_wall(Vector3(0, wy, -half.y - t / 2.0), Vector3(ARENA_SIZE.x + t * 2.0, WALL_HEIGHT, t))
	_add_wall(Vector3(0, wy, half.y + t / 2.0), Vector3(ARENA_SIZE.x + t * 2.0, WALL_HEIGHT, t))
	_add_wall(Vector3(-half.x - t / 2.0, wy, 0), Vector3(t, WALL_HEIGHT, ARENA_SIZE.y))
	_add_wall(Vector3(half.x + t / 2.0, wy, 0), Vector3(t, WALL_HEIGHT, ARENA_SIZE.y))

	for w in MAZE_WALLS:
		var p: Vector3 = w["pos"]
		var s: Vector3 = w["size"]
		_add_wall(Vector3(p.x, s.y / 2.0, p.z), s, Color(0.8, 0.75, 0.65))

	var pen := StaticBody3D.new()
	pen.position = Vector3(SEEKER_PEN_POS.x, wy, SEEKER_PEN_POS.z + 1.8)
	var pen_shape := BoxShape3D.new()
	pen_shape.size = Vector3(3.0, WALL_HEIGHT, t)
	var pen_col := CollisionShape3D.new()
	pen_col.shape = pen_shape
	pen.add_child(pen_col)
	pen.add_child(_make_box(pen_shape.size, Color(0.6, 0.25, 0.25)))
	add_child(pen)

# ---------------------------------------------------------------------------
# Objets interactifs (caisses, murs déplaçables, échelles)
# ---------------------------------------------------------------------------

func _build_props() -> void:
	if not _load_layout():
		for spawn_pos in DEFAULT_CRATE_SPAWNS:
			_spawn_prop(PROP_CRATE, spawn_pos)

func _spawn_prop(type: String, pos: Vector3, rot_y: float = 0.0) -> void:
	var node: Node3D = null
	match type:
		PROP_CRATE:
			node = _make_crate()
		PROP_WALL:
			node = _make_wall_panel()
		PROP_LADDER:
			node = _make_ladder()
	if node == null:
		return
	node.position = pos
	node.rotation.y = rot_y
	add_child(node)
	props.append({"node": node, "type": type, "initial_pos": pos, "initial_rot": rot_y})

func _make_crate() -> RigidBody3D:
	var crate := RigidBody3D.new()
	crate.mass = 2.0
	crate.linear_damp = 1.2
	crate.angular_damp = 3.0
	var phys_mat := PhysicsMaterial.new()
	phys_mat.bounce = 0.1
	phys_mat.friction = 0.8
	crate.physics_material_override = phys_mat

	var shape := BoxShape3D.new()
	shape.size = Vector3(1.0, 1.0, 1.0)
	var col := CollisionShape3D.new()
	col.shape = shape
	crate.add_child(col)

	crate.add_child(_make_box(Vector3(1.0, 1.0, 1.0), Color(0.55, 0.38, 0.22)))
	var plank1 := _make_box(Vector3(1.02, 0.1, 1.02), Color(0.4, 0.26, 0.14))
	plank1.position.y = 0.3
	crate.add_child(plank1)
	var plank2 := _make_box(Vector3(1.02, 0.1, 1.02), Color(0.4, 0.26, 0.14))
	plank2.position.y = -0.3
	crate.add_child(plank2)

	crate.add_to_group("climbable")
	crate.set_meta("prop_type", PROP_CRATE)
	crate.set_meta("climb_height", 1.0)
	return crate

func _make_wall_panel() -> RigidBody3D:
	var panel := RigidBody3D.new()
	panel.mass = 3.0
	panel.linear_damp = 2.0
	panel.angular_damp = 5.0
	var phys_mat := PhysicsMaterial.new()
	phys_mat.bounce = 0.0
	phys_mat.friction = 0.9
	panel.physics_material_override = phys_mat

	var size := Vector3(2.0, 1.6, 0.3)
	var shape := BoxShape3D.new()
	shape.size = size
	var col := CollisionShape3D.new()
	col.shape = shape
	col.position.y = size.y / 2.0
	panel.add_child(col)

	var mesh := _make_box(size, Color(0.65, 0.55, 0.35))
	mesh.position.y = size.y / 2.0
	panel.add_child(mesh)

	panel.add_to_group("grabbable")
	panel.set_meta("prop_type", PROP_WALL)
	panel.set_meta("carried", false)
	return panel

func _make_ladder() -> StaticBody3D:
	var ladder := StaticBody3D.new()
	var size := Vector3(0.6, WALL_HEIGHT, 0.3)
	var shape := BoxShape3D.new()
	shape.size = size
	var col := CollisionShape3D.new()
	col.shape = shape
	col.position.y = size.y / 2.0
	ladder.add_child(col)

	var mesh := _make_box(size, Color(0.7, 0.5, 0.2))
	mesh.position.y = size.y / 2.0
	ladder.add_child(mesh)

	for i in range(4):
		var rung := _make_box(Vector3(0.5, 0.05, 0.05), Color(0.5, 0.35, 0.15))
		rung.position = Vector3(0, 0.4 + i * 0.5, 0.16)
		ladder.add_child(rung)

	ladder.add_to_group("climbable")
	ladder.set_meta("prop_type", PROP_LADDER)
	ladder.set_meta("climb_height", WALL_HEIGHT)
	return ladder

func _reset_props() -> void:
	for p in props:
		var node = p["node"]
		if is_instance_valid(node) and node is RigidBody3D:
			node.freeze = false
			node.set_meta("carried", false)
			node.global_position = p["initial_pos"]
			node.rotation = Vector3(0, p["initial_rot"], 0)
			node.linear_velocity = Vector3.ZERO
			node.angular_velocity = Vector3.ZERO

func _load_layout() -> bool:
	if not FileAccess.file_exists(LAYOUT_SAVE_PATH):
		return false
	var f := FileAccess.open(LAYOUT_SAVE_PATH, FileAccess.READ)
	if f == null:
		return false
	var text := f.get_as_text()
	f.close()
	var data = JSON.parse_string(text)
	if typeof(data) != TYPE_ARRAY or data.is_empty():
		return false
	for entry in data:
		var type: String = entry.get("type", "")
		if type != PROP_CRATE and type != PROP_WALL and type != PROP_LADDER:
			continue
		var pos := Vector3(entry.get("x", 0.0), entry.get("y", 0.5), entry.get("z", 0.0))
		var rot: float = entry.get("rot", 0.0)
		_spawn_prop(type, pos, rot)
	return true

func _save_layout() -> void:
	var data := []
	for p in props:
		var node: Node3D = p["node"]
		if not is_instance_valid(node):
			continue
		data.append({
			"type": p["type"],
			"x": node.position.x,
			"y": node.position.y,
			"z": node.position.z,
			"rot": node.rotation.y,
		})
	var f := FileAccess.open(LAYOUT_SAVE_PATH, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(data))
		f.close()

# ---------------------------------------------------------------------------
# Éditeur d'arène
# ---------------------------------------------------------------------------

func _toggle_editor_mode() -> void:
	editor_mode = not editor_mode
	editor_panel.visible = editor_mode
	editor_hint_label.visible = editor_mode
	if editor_mode:
		Engine.time_scale = 0.0
	else:
		Engine.time_scale = last_training_speed
		Engine.physics_ticks_per_second = int(last_training_speed * 60.0)

func _select_editor_type(type: String) -> void:
	editor_selected_type = type
	editor_remove_mode = false
	_update_editor_hint()

func _toggle_remove_mode(btn: Button) -> void:
	editor_remove_mode = not editor_remove_mode
	btn.text = "🗑 Remove: ON" if editor_remove_mode else "🗑 Remove: OFF"
	_update_editor_hint()

func _update_editor_hint() -> void:
	if editor_remove_mode:
		editor_hint_label.text = "Click a prop to remove it."
	else:
		editor_hint_label.text = "Click the ground to place. Selected: %s" % editor_selected_type.capitalize()

func _save_and_close_editor() -> void:
	_save_layout()
	_toggle_editor_mode()

func _handle_editor_click(screen_pos: Vector2) -> void:
	if camera == null:
		return
	var from: Vector3 = camera.project_ray_origin(screen_pos)
	var dir: Vector3 = camera.project_ray_normal(screen_pos)
	if abs(dir.y) < 0.0001:
		return
	var t: float = -from.y / dir.y
	if t < 0.0:
		return
	var ground_pos: Vector3 = from + dir * t

	if editor_remove_mode:
		_remove_nearest_prop(ground_pos)
	else:
		var height := 0.5 if editor_selected_type == PROP_CRATE else 0.0
		_spawn_prop(editor_selected_type, Vector3(ground_pos.x, height, ground_pos.z))

func _remove_nearest_prop(ground_pos: Vector3) -> void:
	var nearest_idx := -1
	var nearest_dist := 2.0
	for i in range(props.size()):
		var node: Node3D = props[i]["node"]
		if not is_instance_valid(node):
			continue
		var d := Vector2(node.position.x, node.position.z).distance_to(Vector2(ground_pos.x, ground_pos.z))
		if d < nearest_dist:
			nearest_dist = d
			nearest_idx = i
	if nearest_idx >= 0:
		var node: Node3D = props[nearest_idx]["node"]
		if is_instance_valid(node):
			node.queue_free()
		props.remove_at(nearest_idx)

func _build_ui() -> void:
	var canvas := CanvasLayer.new()
	add_child(canvas)

	var title := Label.new()
	title.text = "AI HIDE AND SEEK — Hider vs Seeker"
	title.position = Vector2(20, 12)
	title.add_theme_font_size_override("font_size", 22)
	canvas.add_child(title)

	phase_label = Label.new()
	phase_label.position = Vector2(20, 44)
	phase_label.add_theme_font_size_override("font_size", 16)
	canvas.add_child(phase_label)

	timer_label = Label.new()
	timer_label.position = Vector2(20, 68)
	timer_label.add_theme_font_size_override("font_size", 16)
	canvas.add_child(timer_label)

	score_label = Label.new()
	score_label.text = "Hider %d — %d Seeker" % [score_hider, score_seeker]
	score_label.position = Vector2(20, 92)
	score_label.add_theme_font_size_override("font_size", 16)
	canvas.add_child(score_label)

	cycle_label = Label.new()
	cycle_label.text = "Cycle #%d" % cycle_count
	cycle_label.position = Vector2(20, 116)
	cycle_label.add_theme_font_size_override("font_size", 16)
	cycle_label.modulate = Color(0.6, 0.85, 1.0)
	canvas.add_child(cycle_label)

	var speed_caption := Label.new()
	speed_caption.text = "Training speed:"
	speed_caption.position = Vector2(20, 148)
	speed_caption.add_theme_font_size_override("font_size", 14)
	canvas.add_child(speed_caption)

	speed_status_label = Label.new()
	speed_status_label.text = "1x"
	speed_status_label.position = Vector2(150, 148)
	speed_status_label.add_theme_font_size_override("font_size", 14)
	speed_status_label.modulate = Color(0.6, 1.0, 0.7)
	canvas.add_child(speed_status_label)

	var speeds := [1.0, 2.0, 4.0, 8.0, 16.0, 32.0]
	var btn_x := 20
	var btn_y := 168
	for s in speeds:
		var btn := Button.new()
		btn.text = "%dx" % int(s)
		btn.position = Vector2(btn_x, btn_y)
		btn.custom_minimum_size = Vector2(44, 28)
		btn.pressed.connect(_on_speed_button_pressed.bind(s))
		canvas.add_child(btn)
		btn_x += 48

	# 64x / 128x / 256x / 512x : on teste jusqu'où ça tient avant que le CPU
	# devienne le vrai facteur limitant plutôt que le réglage lui-même.
	var extreme_speeds := [64.0, 128.0, 256.0, 512.0]
	btn_x = 20
	btn_y = 200
	for s in extreme_speeds:
		var btn := Button.new()
		btn.text = "%dx" % int(s)
		btn.position = Vector2(btn_x, btn_y)
		btn.custom_minimum_size = Vector2(130, 28)
		btn.modulate = Color(1.0, 0.6, 0.5)
		btn.pressed.connect(_on_speed_button_pressed.bind(s))
		canvas.add_child(btn)
		btn_x += 138

	status_label = Label.new()
	status_label.position = Vector2(20, 604)
	status_label.add_theme_font_size_override("font_size", 14)
	status_label.modulate = Color(1.0, 0.8, 0.4)
	status_label.text = "Waiting for the Python training connection (run train.py)…"
	canvas.add_child(status_label)

	_build_editor_ui(canvas)

func _build_editor_ui(canvas: CanvasLayer) -> void:
	var edit_btn := Button.new()
	edit_btn.text = "🛠 Edit Arena"
	edit_btn.position = Vector2(880, 12)
	edit_btn.custom_minimum_size = Vector2(130, 32)
	edit_btn.pressed.connect(_toggle_editor_mode)
	canvas.add_child(edit_btn)

	editor_panel = VBoxContainer.new()
	editor_panel.position = Vector2(880, 52)
	editor_panel.visible = false
	canvas.add_child(editor_panel)

	var crate_btn := Button.new()
	crate_btn.text = "📦 Crate (climbable)"
	crate_btn.pressed.connect(_select_editor_type.bind(PROP_CRATE))
	editor_panel.add_child(crate_btn)

	var wall_btn := Button.new()
	wall_btn.text = "🧱 Wall (movable)"
	wall_btn.pressed.connect(_select_editor_type.bind(PROP_WALL))
	editor_panel.add_child(wall_btn)

	var ladder_btn := Button.new()
	ladder_btn.text = "🪜 Ladder (climbable)"
	ladder_btn.pressed.connect(_select_editor_type.bind(PROP_LADDER))
	editor_panel.add_child(ladder_btn)

	var remove_btn := Button.new()
	remove_btn.text = "🗑 Remove: OFF"
	remove_btn.pressed.connect(_toggle_remove_mode.bind(remove_btn))
	editor_panel.add_child(remove_btn)

	var save_btn := Button.new()
	save_btn.text = "💾 Save & Close"
	save_btn.modulate = Color(0.6, 1.0, 0.7)
	save_btn.pressed.connect(_save_and_close_editor)
	editor_panel.add_child(save_btn)

	editor_hint_label = Label.new()
	editor_hint_label.text = "Click the ground to place. Selected: Crate"
	editor_hint_label.position = Vector2(880, 232)
	editor_hint_label.custom_minimum_size = Vector2(240, 60)
	editor_hint_label.add_theme_font_size_override("font_size", 13)
	editor_hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD
	editor_hint_label.visible = false
	canvas.add_child(editor_hint_label)

func _spawn_agents() -> void:
	var agent_scene := preload("res://src/Agent.tscn")

	hider = agent_scene.instantiate()
	hider.role = Agent.Role.HIDER
	hider.game = self
	hider.global_position = random_hider_spawn()
	add_child(hider)

	seeker = agent_scene.instantiate()
	seeker.role = Agent.Role.SEEKER
	seeker.game = self
	seeker.global_position = SEEKER_PEN_POS
	seeker.can_act = false
	seeker.freeze = true
	add_child(seeker)

	camera = Camera3D.new()
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = 26.0
	var mid: Vector3 = (hider.global_position + seeker.global_position) / 2.0
	camera.position = mid + Vector3(16, 20, 16)
	camera.look_at(mid, Vector3.UP)
	camera.current = true
	add_child(camera)

func _on_speed_button_pressed(speed: float) -> void:
	last_training_speed = speed
	# Vitesse VISUELLE : time_scale accelere le temps de jeu. La cadence de
	# physique reste 60 ticks/seconde de jeu (mouvement identique au x1) :
	# multiplier les ticks par la vitesse ferait exploser le cout CPU
	# (~0.55 ms/tick Jolt) et x8+ ramperait au lieu d'accelerer.
	Engine.time_scale = speed
	Engine.physics_ticks_per_second = 60
	Engine.max_physics_steps_per_frame = 256
	# Chaque decision = un aller-retour reseau avec Python (~7 ms, ~136/s max).
	# On espace les decisions avec la vitesse (ar = 2x la vitesse) pour que le
	# budget reseau tienne : x1=7.5, x2=15, x4=30, x8=30, x16=30 decisions/s.
	if sync != null:
		sync.action_repeat = int(clampf(max(8.0, speed * 2.0), 8.0, 256.0))
	if speed_status_label != null:
		speed_status_label.text = "%dx" % int(speed)

func _build_sync() -> void:
	sync = Sync.new()
	sync.name = "Sync"
	sync.speed_up = 1.0
	sync.action_repeat = 8
	add_child(sync)

func random_hider_spawn() -> Vector3:
	var half := ARENA_SIZE / 2.0
	var margin := 3.0
	for i in range(60):
		var pos := Vector3(randf_range(-half.x + margin, half.x - margin), 0.6, randf_range(-half.y + margin, half.y - margin))
		if pos.distance_to(SEEKER_PEN_POS) < 6.0:
			continue
		if _overlaps_wall(pos):
			continue
		return pos
	return Vector3(0, 0.6, -8)

func _overlaps_wall(pos: Vector3) -> bool:
	var safety_margin := 1.2
	for w in MAZE_WALLS:
		var p: Vector3 = w["pos"]
		var s: Vector3 = w["size"]
		if abs(pos.x - p.x) < (s.x / 2.0 + safety_margin) and abs(pos.z - p.z) < (s.z / 2.0 + safety_margin):
			return true
	return false

func _update_camera() -> void:
	if camera == null:
		return
	var mid := Vector3.ZERO
	var count := 0
	if hider != null and is_instance_valid(hider):
		mid += hider.global_position
		count += 1
	if seeker != null and is_instance_valid(seeker):
		mid += seeker.global_position
		count += 1
	if count == 0:
		return
	mid /= float(count)
	var target_pos: Vector3 = mid + Vector3(16, 20, 16)
	camera.position = camera.position.lerp(target_pos, 0.05)
	camera.look_at(mid, Vector3.UP)

func _start_phase(new_phase: int) -> void:
	phase = new_phase
	match new_phase:
		Phase.HIDING:
			phase_timer = HIDING_TIME
			phase_label.text = "🙈 Prep: the hider is hiding..."
			if seeker != null and is_instance_valid(seeker):
				seeker.freeze = true
				seeker.can_act = false
		Phase.SEEKING:
			phase_timer = SEEKING_TIME
			seeking_elapsed = 0.0
			phase_label.text = "🔎 Searching!"
			if seeker != null and is_instance_valid(seeker):
				seeker.freeze = false
				seeker.can_act = true

func _check_catch() -> bool:
	if seeking_elapsed < CATCH_GRACE_PERIOD:
		return false
	if hider == null or seeker == null or not is_instance_valid(hider) or not is_instance_valid(seeker):
		return false
	return hider.global_position.distance_to(seeker.global_position) <= CATCH_DISTANCE

func _finish_round(seeker_won: bool) -> void:
	if seeker_won:
		score_seeker += 1
		phase_label.text = "🔎 The seeker found the hider!"
		if hider != null and is_instance_valid(hider):
			hider.ai_controller.reward -= 50.0
		if seeker != null and is_instance_valid(seeker):
			seeker.ai_controller.reward += 50.0
	else:
		score_hider += 1
		phase_label.text = "🙈 The hider survived the whole time!"
		if hider != null and is_instance_valid(hider):
			hider.ai_controller.reward += 20.0
		if seeker != null and is_instance_valid(seeker):
			seeker.ai_controller.reward -= 20.0
	score_label.text = "Hider %d — %d Seeker" % [score_hider, score_seeker]

	cycle_count += 1
	cycle_label.text = "Cycle #%d" % cycle_count
	_save_progress()

	for agent in [hider, seeker]:
		if agent != null and is_instance_valid(agent):
			agent.ai_controller.done = true
			agent.ai_controller.needs_reset = true

	_reset_props()
	_start_phase(Phase.HIDING)
