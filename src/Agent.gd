class_name Agent
extends RigidBody3D

enum Role { HIDER, SEEKER }

const MODEL_HIDER_PATH := "res://src/assets/characters/character-a.glb"
const MODEL_SEEKER_PATH := "res://src/assets/characters/character-h.glb"

const RING_RADIUS_INNER := 0.5
const RING_RADIUS_OUTER := 0.68
const VISION_RANGE := 11.0
const VISION_HALF_ANGLE_DEG := 50.0
const VISION_SEGMENTS := 16
const FACE_LERP_SPEED := 0.15
const MODEL_FACING_OFFSET_DEG := 180.0 # le modèle Kenney a le dos tourné vers -Z

const FALLBACK_BODY_RADIUS := 0.35
const FALLBACK_BODY_HEIGHT := 1.0

const MOVE_FORCE := 26.0
const MAX_SPEED := 7.0
const CATCH_VIEW_DISTANCE := 12.0
const LIDAR_MAX_DIST := 10.0
const LIDAR_DIRS := [
	Vector3(0, 0, -1), Vector3(1, 0, -1), Vector3(1, 0, 0), Vector3(1, 0, 1),
	Vector3(0, 0, 1), Vector3(-1, 0, 1), Vector3(-1, 0, 0), Vector3(-1, 0, -1),
]

const DIRECTIONS := {
	"nord": Vector3(0, 0, -1),
	"sud": Vector3(0, 0, 1),
	"est": Vector3(1, 0, 0),
	"ouest": Vector3(-1, 0, 0),
	"nord-est": Vector3(1, 0, -1),
	"nord-ouest": Vector3(-1, 0, -1),
	"sud-est": Vector3(1, 0, 1),
	"sud-ouest": Vector3(-1, 0, 1),
	"stop": Vector3.ZERO,
}

@export var role: int = Role.HIDER

var can_act: bool = true
var current_dir: Vector3 = Vector3.ZERO
var game: Node = null # référence vers Main, assignée après instanciation

var ai_controller: AIController3D
var thought_label: Label3D

var visual_root: Node3D
var character_instance: Node3D
var anim_player: AnimationPlayer
var vision_mesh: MeshInstance3D
var vision_mat: StandardMaterial3D
var facing_dir: Vector3 = Vector3(0, 0, -1)
var currently_visible_opponent: bool = false
var model_height: float = 1.8

var reward_anchor_pos: Vector3 = Vector3.ZERO
var reward_anchor_timer: float = 0.0
const REWARD_ANCHOR_INTERVAL := 2.0

var prev_opponent_distance: float = -1.0

const CLIMB_RANGE := 2.2
const GRAB_RANGE := 2.2
const ELEVATE_SPEED := 3.0
const CARRY_OFFSET := Vector3(0, 0, -1.3)

var is_elevated: bool = false
var elevation_target: float = 0.0
var is_carrying: bool = false
var carried_object: Node3D = null

func _ready() -> void:
	add_to_group("agents")
	linear_damp = 2.0
	angular_damp = 6.0
	axis_lock_angular_x = true
	axis_lock_angular_z = true
	contact_monitor = true
	max_contacts_reported = 4
	mass = 1.0

	var phys_mat := PhysicsMaterial.new()
	phys_mat.bounce = 0.1
	phys_mat.friction = 0.7
	physics_material_override = phys_mat

	# Collision continue : sans CCD, a x4+ (boutons de vitesse) le corps se
	# deplace de >0.5 m par pas de physique et traverse le sol (1 m) ou les
	# murs. CCD = sweep de collision a chaque pas, les agents restent au sol.
	continuous_cd = true

	_build_visual()
	_build_vision_cone()
	_build_collision()

	ai_controller = $AIController3D
	ai_controller.reset_after = 1000000 # les manches sont gérées par Main, pas par ce minuteur interne
	ai_controller.init(self)

# ---------------------------------------------------------------------------
# Construction visuelle
# ---------------------------------------------------------------------------

func _role_color() -> Color:
	return Color(0.95, 0.3, 0.25) if role == Role.SEEKER else Color(0.25, 0.55, 0.95)

func _build_visual() -> void:
	visual_root = Node3D.new()
	add_child(visual_root)

	var base_color := _role_color()

	var ring := TorusMesh.new()
	ring.inner_radius = RING_RADIUS_INNER
	ring.outer_radius = RING_RADIUS_OUTER
	var ring_mi := MeshInstance3D.new()
	ring_mi.mesh = ring
	ring_mi.position.y = 0.03
	var ring_mat := StandardMaterial3D.new()
	ring_mat.albedo_color = base_color
	ring_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	ring_mat.emission_enabled = true
	ring_mat.emission = base_color
	ring_mat.emission_energy_multiplier = 1.4
	ring_mi.material_override = ring_mat
	visual_root.add_child(ring_mi)

	var model_path := MODEL_HIDER_PATH if role == Role.HIDER else MODEL_SEEKER_PATH
	var packed: PackedScene = load(model_path) if ResourceLoader.exists(model_path) else null
	if packed != null:
		character_instance = packed.instantiate()
		visual_root.add_child(character_instance)
		character_instance.rotation.y = deg_to_rad(MODEL_FACING_OFFSET_DEG)
		_tint_character(character_instance, base_color)
		anim_player = _find_animation_player(character_instance)
		var aabb := _get_combined_aabb(character_instance)
		if aabb.size.y > 0.1:
			model_height = aabb.size.y
			character_instance.position.y -= aabb.position.y
	else:
		push_warning("Model not found: %s — using fallback visual." % model_path)
		_build_fallback_visual(base_color)

	thought_label = Label3D.new()
	thought_label.position.y = model_height + 0.5
	thought_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	thought_label.font_size = 32
	thought_label.outline_size = 8
	thought_label.no_depth_test = true
	visual_root.add_child(thought_label)
	_set_thought("ready")

func _tint_character(node: Node, color: Color) -> void:
	if node is MeshInstance3D:
		var mesh_instance: MeshInstance3D = node
		var mesh: Mesh = mesh_instance.mesh
		if mesh != null:
			for i in range(mesh.get_surface_count()):
				var mat: Material = mesh_instance.get_active_material(i)
				if mat is StandardMaterial3D:
					var dup: StandardMaterial3D = mat.duplicate()
					dup.albedo_color = color
					mesh_instance.set_surface_override_material(i, dup)
	for child in node.get_children():
		_tint_character(child, color)

func _build_fallback_visual(base_color: Color) -> void:
	model_height = FALLBACK_BODY_HEIGHT + FALLBACK_BODY_RADIUS * 2.0

	var body_capsule := CapsuleMesh.new()
	body_capsule.radius = FALLBACK_BODY_RADIUS
	body_capsule.height = FALLBACK_BODY_HEIGHT
	var body_mi := MeshInstance3D.new()
	body_mi.mesh = body_capsule
	body_mi.position.y = FALLBACK_BODY_HEIGHT / 2.0 + FALLBACK_BODY_RADIUS
	var body_mat := StandardMaterial3D.new()
	body_mat.albedo_color = base_color.lightened(0.15)
	body_mi.material_override = body_mat
	visual_root.add_child(body_mi)

	var head_sphere := SphereMesh.new()
	head_sphere.radius = 0.28
	head_sphere.height = 0.56
	var head_mi := MeshInstance3D.new()
	head_mi.mesh = head_sphere
	head_mi.position.y = FALLBACK_BODY_HEIGHT + FALLBACK_BODY_RADIUS + 0.28
	var head_mat := StandardMaterial3D.new()
	head_mat.albedo_color = Color(0.9, 0.9, 0.92)
	head_mi.material_override = head_mat
	visual_root.add_child(head_mi)

func _find_animation_player(node: Node) -> AnimationPlayer:
	if node is AnimationPlayer:
		var anim: AnimationPlayer = node
		return anim
	for child in node.get_children():
		var found := _find_animation_player(child)
		if found != null:
			return found
	return null

func _get_combined_aabb(node: Node3D) -> AABB:
	var result := AABB()
	var has_any := false
	if node is VisualInstance3D:
		var visual_instance: VisualInstance3D = node
		result = visual_instance.global_transform * visual_instance.get_aabb()
		has_any = true
	for child in node.get_children():
		if child is Node3D:
			var child3d: Node3D = child
			var child_aabb := _get_combined_aabb(child3d)
			if not has_any:
				result = child_aabb
				has_any = true
			elif child_aabb.size != Vector3.ZERO:
				result = result.merge(child_aabb)
	return result

func _build_collision() -> void:
	var shape := CapsuleShape3D.new()
	shape.radius = clamp(model_height * 0.18, 0.25, 0.45)
	shape.height = max(model_height, 1.0)
	var col := CollisionShape3D.new()
	col.shape = shape
	col.position.y = shape.height / 2.0
	add_child(col)

func _vision_color(alert: bool) -> Color:
	if alert:
		return Color(0.95, 0.15, 0.1, 0.45)
	var c := _role_color()
	return Color(c.r, c.g, c.b, 0.16)

func _build_vision_cone() -> void:
	vision_mat = StandardMaterial3D.new()
	vision_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	vision_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	vision_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	vision_mat.albedo_color = _vision_color(false)

	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var half_angle := deg_to_rad(VISION_HALF_ANGLE_DEG)
	var apex := Vector3.ZERO
	var prev_point: Vector3 = Vector3(sin(-half_angle), 0.0, -cos(-half_angle)) * VISION_RANGE
	for i in range(1, VISION_SEGMENTS + 1):
		var t: float = float(i) / float(VISION_SEGMENTS)
		var angle: float = lerp(-half_angle, half_angle, t)
		var point: Vector3 = Vector3(sin(angle), 0.0, -cos(angle)) * VISION_RANGE
		st.add_vertex(apex)
		st.add_vertex(prev_point)
		st.add_vertex(point)
		prev_point = point
	var mesh := st.commit()

	vision_mesh = MeshInstance3D.new()
	vision_mesh.mesh = mesh
	vision_mesh.material_override = vision_mat
	vision_mesh.position.y = 0.04
	visual_root.add_child(vision_mesh)

# ---------------------------------------------------------------------------
# Boucle de jeu
# ---------------------------------------------------------------------------

func _physics_process(delta: float) -> void:
	# filet de securite : si l'agent passe sous l'arene (chute, bug physique),
	# on le respawne au lieu de le laisser tomber dans le vide
	if global_position.y < -2.0:
		ai_controller.needs_reset = true
		return

	if ai_controller.needs_reset:
		ai_controller.reset()
		_do_reset()
		return

	currently_visible_opponent = can_see_opponent()

	if not can_act:
		_update_visuals(delta)
		return

	if ai_controller.heuristic == "model":
		_apply_step_reward_shaping(delta)
	else:
		current_dir = Vector3.ZERO
		_set_thought("waiting for training…")

	_apply_elevation(delta)

	if current_dir != Vector3.ZERO and linear_velocity.length() < MAX_SPEED:
		apply_central_force(current_dir.normalized() * MOVE_FORCE)

	_update_visuals(delta)

func _update_visuals(delta: float) -> void:
	var target_dir := current_dir
	if target_dir == Vector3.ZERO and linear_velocity.length() > 0.3:
		target_dir = linear_velocity
	if target_dir != Vector3.ZERO:
		facing_dir = facing_dir.lerp(target_dir.normalized(), FACE_LERP_SPEED).normalized()
	if visual_root != null and facing_dir.length() > 0.01:
		# regarde a plat (yaw uniquement) : evite le warning "up vectors are
		# colinear" spamme a chaque tick quand l'agent tombe (et le modele
		# reste droit au lieu de pencher)
		var flat := Vector3(facing_dir.x, 0.0, facing_dir.z)
		if flat.length() > 0.05:
			visual_root.look_at(visual_root.global_position + flat, Vector3.UP)

	if vision_mat != null:
		vision_mat.albedo_color = _vision_color(currently_visible_opponent)

	if anim_player != null:
		var speed := linear_velocity.length()
		var target_anim := "walk" if speed > 0.6 else "idle"
		if anim_player.has_animation(target_anim) and anim_player.current_animation != target_anim:
			anim_player.play(target_anim)

func _do_reset() -> void:
	current_dir = Vector3.ZERO
	linear_velocity = Vector3.ZERO
	angular_velocity = Vector3.ZERO
	rotation = Vector3.ZERO
	if is_carrying:
		_release_carried()
	is_elevated = false
	elevation_target = 0.0
	gravity_scale = 1.0
	if role == Role.HIDER:
		global_position = game.random_hider_spawn() if game != null else Vector3(0, 0.6, 0)
		freeze = false
		can_act = true
	else:
		global_position = game.SEEKER_PEN_POS if game != null else Vector3.ZERO
		freeze = true
		can_act = false
	reward_anchor_pos = global_position
	reward_anchor_timer = REWARD_ANCHOR_INTERVAL
	prev_opponent_distance = -1.0
	_set_thought("↻ new round")

# ---------------------------------------------------------------------------
# Interaction avec les objets (grimper, transporter)
# ---------------------------------------------------------------------------

func handle_interact(interact_action: int) -> void:
	# 0 = rien, 1 = attraper/lâcher, 2 = grimper/descendre
	if not can_act:
		return
	if interact_action == 1:
		_toggle_grab()
	elif interact_action == 2:
		_toggle_climb()

func _toggle_grab() -> void:
	if is_carrying:
		_release_carried()
		return
	if game == null:
		return
	var target: Node3D = game.get_nearest_grabbable(global_position)
	if target != null and global_position.distance_to(target.global_position) <= GRAB_RANGE:
		_grab(target)

func _grab(target: Node3D) -> void:
	is_carrying = true
	carried_object = target
	target.set_meta("carried", true)
	if target is RigidBody3D:
		var target_body: RigidBody3D = target
		target_body.freeze = true
		target_body.linear_velocity = Vector3.ZERO
		target_body.angular_velocity = Vector3.ZERO
	var old_parent := target.get_parent()
	if old_parent != null:
		old_parent.remove_child(target)
	add_child(target)
	target.position = CARRY_OFFSET
	target.rotation = Vector3.ZERO

func _release_carried() -> void:
	if carried_object == null or not is_instance_valid(carried_object):
		is_carrying = false
		carried_object = null
		return
	var obj := carried_object
	var world_pos: Vector3 = obj.global_position
	var world_rot_y: float = obj.global_rotation.y
	remove_child(obj)
	if game != null:
		game.add_child(obj)
	obj.global_position = world_pos
	obj.rotation = Vector3(0, world_rot_y, 0)
	obj.set_meta("carried", false)
	if obj is RigidBody3D:
		var obj_body: RigidBody3D = obj
		obj_body.freeze = false
		obj_body.linear_velocity = Vector3.ZERO
	is_carrying = false
	carried_object = null

func _toggle_climb() -> void:
	if is_elevated:
		is_elevated = false
		elevation_target = 0.0
		return
	if game == null:
		return
	var target: Node3D = game.get_nearest_climbable(global_position)
	if target != null and global_position.distance_to(target.global_position) <= CLIMB_RANGE:
		is_elevated = true
		elevation_target = target.get_meta("climb_height", 1.0)

func _apply_elevation(delta: float) -> void:
	if is_elevated:
		gravity_scale = 0.0
		var target_y: float = elevation_target + 0.6
		global_position.y = move_toward(global_position.y, target_y, ELEVATE_SPEED * delta)
		linear_velocity.y = 0.0
	elif gravity_scale == 0.0:
		gravity_scale = 1.0

# ---------------------------------------------------------------------------
# Perception
# ---------------------------------------------------------------------------

func get_opponent() -> Node3D:
	if game == null:
		return null
	return game.seeker if role == Role.HIDER else game.hider

func can_see_opponent() -> bool:
	var opp := get_opponent()
	if opp == null or not is_instance_valid(opp) or game == null:
		return false
	if global_position.distance_to(opp.global_position) > CATCH_VIEW_DISTANCE:
		return false
	return game.has_line_of_sight(self, opp)

func get_lidar() -> Array:
	var space_state := get_world_3d().direct_space_state
	var dists: Array = []
	for d in LIDAR_DIRS:
		var from: Vector3 = global_position + Vector3(0, 0.5, 0)
		var to: Vector3 = from + d.normalized() * LIDAR_MAX_DIST
		var query := PhysicsRayQueryParameters3D.create(from, to)
		query.exclude = [get_rid()]
		var result := space_state.intersect_ray(query)
		if result.is_empty():
			dists.append(1.0)
		else:
			dists.append(from.distance_to(result["position"]) / LIDAR_MAX_DIST)
	return dists

# ---------------------------------------------------------------------------
# Récompenses
# ---------------------------------------------------------------------------

func _apply_step_reward_shaping(delta: float) -> void:
	if game == null:
		return
	if role == Role.SEEKER:
		ai_controller.reward -= 0.1 * delta
		# bonus basé sur le déplacement NET toutes les 2 secondes (pas la vitesse
		# instantanée) : tourner en rond sur soi-même ne rapporte rien, seul un
		# vrai déplacement dans l'arène compte. Normalisé large (16) pour ne pas
		# plafonner trop tôt et laisser une marge de progression.
		reward_anchor_timer -= delta
		if reward_anchor_timer <= 0.0:
			var net_displacement := global_position.distance_to(reward_anchor_pos)
			ai_controller.reward += clamp(net_displacement / 16.0, 0.0, 1.0) * 0.6
			reward_anchor_pos = global_position
			reward_anchor_timer = REWARD_ANCHOR_INTERVAL
		# récompense CONTINUE liée à la distance actuelle par rapport à son poste
		# de départ : contrairement au bonus ci-dessus (qui plafonne), celle-ci
		# pousse activement à s'éloigner franchement plutôt que de rester dans
		# un petit périmètre proche du spawn.
		var dist_from_pen := global_position.distance_to(game.SEEKER_PEN_POS)
		ai_controller.reward += clamp(dist_from_pen / 20.0, 0.0, 1.0) * 0.15 * delta
		if currently_visible_opponent:
			ai_controller.reward += 0.15 * delta
			# incitation directe à FONCER sur le cacheur une fois repéré, pas
			# juste tourner autour à distance constante : récompense la
			# réduction réelle de distance d'une frame à l'autre.
			var opp := get_opponent()
			if opp != null:
				var dist := global_position.distance_to(opp.global_position)
				if prev_opponent_distance >= 0.0:
					ai_controller.reward += clamp(prev_opponent_distance - dist, -1.0, 1.0) * 0.4
				prev_opponent_distance = dist
		else:
			prev_opponent_distance = -1.0
	else:
		ai_controller.reward += 0.2 * delta
		if currently_visible_opponent:
			ai_controller.reward -= 0.5 * delta
		if global_position.distance_to(game.SEEKER_PEN_POS) < 5.0:
			ai_controller.reward -= 0.3 * delta

func set_live_thought(direction_key: String) -> void:
	_set_thought(direction_key)

func _set_thought(text: String) -> void:
	if thought_label == null:
		return
	var role_text := "🙈 HIDER" if role == Role.HIDER else "🔎 SEEKER"
	thought_label.text = "%s\n%s" % [role_text, text.substr(0, 40)]
