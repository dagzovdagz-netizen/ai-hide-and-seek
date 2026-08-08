"""
OBSOLÈTE — ce script entraîne un seul cerveau PARTAGÉ par les deux personnages.
Utilise plutôt train_hider.py et train_seeker.py (deux cerveaux séparés, chacun
entraîné contre la dernière version figée de l'autre). Conservé uniquement
pour référence / si tu veux revenir au cerveau unique.

Entraîne les IA du jeu par apprentissage par renforcement (PPO).

Utilisation (depuis le dossier du projet, jeux-de-test) :
  1. Lance ce script avec le Python DÉDIÉ au projet (pas le Python système) :
       venv\\Scripts\\python.exe train.py
  2. Il attend une connexion sur le port 11008.
  3. Ouvre le projet dans Godot et appuie sur F5 (Lancer).
     La fenêtre du jeu se connecte automatiquement au script Python
     et l'entraînement démarre EN DIRECT dans la fenêtre du jeu.

Reprise automatique : à chaque lancement, ce script cherche un modèle déjà
entraîné (modele_cache_cache.zip, ou à défaut le dernier point de sauvegarde
dans ./checkpoints/) et CONTINUE l'entraînement dessus au lieu de repartir
de zéro — même après un redémarrage complet du PC.

Pour vérifier que ça apprend vraiment : lance, dans un autre terminal,
  venv\\Scripts\\tensorboard.exe --logdir tensorboard_logs
puis ouvre l'URL affichée (http://localhost:6006) et regarde la courbe
"rollout/ep_rew_mean" — si elle monte globalement (avec du bruit, c'est
normal), les IA progressent. La console affiche aussi ces chiffres
directement toutes les ~1000 étapes.
"""

import glob
import os

from godot_rl.core.godot_env import GodotEnv
from godot_rl.wrappers.stable_baselines_wrapper import StableBaselinesGodotEnv
from stable_baselines3 import PPO
from stable_baselines3.common.callbacks import CheckpointCallback
from stable_baselines3.common.vec_env import VecMonitor

SAVE_PATH = "modele_cache_cache"
CHECKPOINT_DIR = "./checkpoints/"
PORT = 11008
TIMESTEPS_PER_SESSION = 500_000

# délai d'attente de la connexion Godot (60s par défaut = trop court le temps de
# basculer sur l'éditeur et d'appuyer sur Play, surtout au premier import des assets)
GodotEnv.DEFAULT_TIMEOUT = 300


def find_resume_path():
	final_path = f"{SAVE_PATH}.zip"
	if os.path.exists(final_path):
		return final_path
	checkpoints = glob.glob(os.path.join(CHECKPOINT_DIR, "cache_cache_*_steps.zip"))
	if checkpoints:
		checkpoints.sort(key=os.path.getmtime)
		return checkpoints[-1]
	return None


if __name__ == "__main__":
	env = StableBaselinesGodotEnv(env_path=None, port=PORT)
	# le wrapper Godot ne signale pas la fin de manche à SB3 tout seul :
	# VecMonitor la détecte (via "done") et alimente rollout/ep_rew_mean etc.
	env = VecMonitor(env)

	checkpoint_callback = CheckpointCallback(
		save_freq=10_000,
		save_path=CHECKPOINT_DIR,
		name_prefix="cache_cache",
	)

	resume_path = find_resume_path()
	if resume_path:
		print(f"Modèle existant trouvé ({resume_path}) — reprise de l'entraînement là où il s'était arrêté.")
		model = PPO.load(resume_path, env=env, tensorboard_log="./tensorboard_logs/")
	else:
		print("Aucun modèle existant — démarrage d'un nouvel entraînement.")
		model = PPO(
			"MultiInputPolicy",
			env,
			verbose=1,
			n_steps=512,
			batch_size=64,
			learning_rate=3e-4,
			tensorboard_log="./tensorboard_logs/",
		)

	print(f"Total déjà entraîné jusqu'ici : {model.num_timesteps} étapes.")
	print("En attente que le jeu Godot se connecte (lance le projet et appuie sur F5)...")

	try:
		model.learn(
			total_timesteps=TIMESTEPS_PER_SESSION,
			callback=checkpoint_callback,
			reset_num_timesteps=False,
			tb_log_name="PPO",
		)
	except KeyboardInterrupt:
		print("Entraînement interrompu manuellement, sauvegarde en cours...")
	finally:
		model.save(SAVE_PATH)
		env.close()
		print(f"Modèle sauvegardé dans {SAVE_PATH}.zip (total : {model.num_timesteps} étapes)")
