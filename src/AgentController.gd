extends AIController3D

const NEARBY_PROP_NORM_DIST := 10.0

func get_obs() -> Dictionary:
	var game = _player.game
	var half: Vector2 = (game.arena_size / 2.0) if game != null else Vector2(12, 12)

	var pos_x: float = clamp(_player.global_position.x / half.x, -1.0, 1.0)
	var pos_z: float = clamp(_player.global_position.z / half.y, -1.0, 1.0)
	var role_flag: float = 0.0 if _player.role == Agent.Role.HIDER else 1.0

	var phase_flag := 0.0
	var time_norm := 0.0
	if game != null:
		phase_flag = 1.0 if game.is_seeking_phase() else 0.0
		time_norm = clamp(game.phase_timer / game.phase_total_time(), 0.0, 1.0)

	var opp_visible := false
	var opp_rel_x := 0.0
	var opp_rel_z := 0.0
	var opp = _player.get_opponent()
	if opp != null and is_instance_valid(opp):
		opp_visible = _player.can_see_opponent()
		if opp_visible:
			opp_rel_x = clamp((opp.global_position.x - _player.global_position.x) / 20.0, -1.0, 1.0)
			opp_rel_z = clamp((opp.global_position.z - _player.global_position.z) / 20.0, -1.0, 1.0)

	var climb_dist := 1.0
	var grab_dist := 1.0
	if game != null:
		var climbable = game.get_nearest_climbable(_player.global_position)
		if climbable != null:
			climb_dist = clamp(_player.global_position.distance_to(climbable.global_position) / NEARBY_PROP_NORM_DIST, 0.0, 1.0)
		var grabbable = game.get_nearest_grabbable(_player.global_position)
		if grabbable != null:
			grab_dist = clamp(_player.global_position.distance_to(grabbable.global_position) / NEARBY_PROP_NORM_DIST, 0.0, 1.0)

	var obs: Array = [
		pos_x, pos_z, role_flag, phase_flag, time_norm,
		(1.0 if opp_visible else 0.0), opp_rel_x, opp_rel_z,
		(1.0 if _player.is_elevated else 0.0), (1.0 if _player.is_carrying else 0.0),
		climb_dist, grab_dist,
	]
	obs.append_array(_player.get_lidar())
	return {"obs": obs}

func get_reward() -> float:
	return reward

func get_action_space() -> Dictionary:
	return {
		"move": {"size": 9, "action_type": "discrete"},
		"interact": {"size": 3, "action_type": "discrete"},
	}

func set_action(action) -> void:
	var idx: int = int(action["move"])
	var keys: Array = _player.DIRECTIONS.keys()
	if idx >= 0 and idx < keys.size():
		var dir_key: String = keys[idx]
		_player.current_dir = _player.DIRECTIONS[dir_key]
		_player.set_live_thought(dir_key)

	var interact_idx: int = int(action["interact"])
	_player.handle_interact(interact_idx)
