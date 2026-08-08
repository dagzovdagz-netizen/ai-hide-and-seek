class_name MusicPlayer
extends Node

## Ambiance sonore calme, indépendante des manches de jeu : démarre une fois
## au lancement et ne s'arrête jamais. Les pistes sont mélangées aléatoirement
## et enchaînées en fondu, pour ne jamais donner l'impression de boucler.
##
## Le fondu utilise l'horloge réelle (Time.get_ticks_msec), pas un Tween ni
## un delta classique, pour ne JAMAIS être affecté par Engine.time_scale —
## la musique garde toujours le même rythme, même en entraînement accéléré.

const TRACKS := [
	"res://src/assets/music/ambient_loop_isaiah658.ogg",
	"res://src/assets/music/heavenly_loop.ogg",
	"res://src/assets/music/calm_ambient_synthwave.mp3",
	"res://src/assets/music/ambient_caller.mp3",
	"res://src/assets/music/ambient_monoliths.mp3",
	"res://src/assets/music/ambient_booya.mp3",
]

const VOLUME_DB := -12.0
const SILENT_DB := -80.0
const CROSSFADE_TIME := 3.0

var players: Array = []
var active_index := 0
var queue: Array = []
var last_track: String = ""

var _fading_in: AudioStreamPlayer = null
var _fading_out: AudioStreamPlayer = null
var _fade_start_msec: int = 0
var _fade_active: bool = false

func _ready() -> void:
	for i in range(2):
		var p := AudioStreamPlayer.new()
		p.volume_db = SILENT_DB
		p.pitch_scale = 1.0
		add_child(p)
		players.append(p)

	_refill_queue()
	_play_next(true)

func _process(_delta: float) -> void:
	if not _fade_active:
		return
	var elapsed: float = float(Time.get_ticks_msec() - _fade_start_msec) / 1000.0
	var t: float = clamp(elapsed / CROSSFADE_TIME, 0.0, 1.0)
	if _fading_in != null:
		_fading_in.volume_db = lerp(SILENT_DB, VOLUME_DB, t)
	if _fading_out != null:
		_fading_out.volume_db = lerp(VOLUME_DB, SILENT_DB, t)
	if t >= 1.0:
		if _fading_out != null:
			_fading_out.stop()
		_fade_active = false
		_fading_in = null
		_fading_out = null

func _refill_queue() -> void:
	queue = TRACKS.duplicate()
	queue.shuffle()
	# évite d'enchaîner deux fois de suite exactement le même morceau
	if queue.size() > 1 and queue[0] == last_track:
		var tmp = queue[0]
		queue[0] = queue[1]
		queue[1] = tmp

func _play_next(first: bool = false) -> void:
	if queue.is_empty():
		_refill_queue()
	var path: String = queue.pop_front()
	last_track = path

	var stream: AudioStream = load(path)
	if stream == null:
		call_deferred("_play_next")
		return

	var incoming: AudioStreamPlayer = players[active_index]
	var outgoing: AudioStreamPlayer = players[1 - active_index]

	incoming.stream = stream
	incoming.volume_db = SILENT_DB
	incoming.pitch_scale = 1.0
	incoming.play()
	incoming.finished.connect(_play_next, CONNECT_ONE_SHOT)

	_fading_in = incoming
	_fading_out = outgoing if (not first and outgoing.playing) else null
	_fade_start_msec = Time.get_ticks_msec()
	_fade_active = true

	active_index = 1 - active_index
