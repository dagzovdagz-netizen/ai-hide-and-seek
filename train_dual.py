"""
Trains BOTH brains (hider and seeker) AT THE SAME TIME, in the same session,
each one learning to counter the other as they both improve — a real arms
race, not alternating turns.

Why this needs custom code: stable-baselines3's normal PPO only knows how to
train ONE policy per call. Here we manually reproduce PPO's own rollout/train
cycle (the same logic SB3 uses internally) but run it TWICE per step — once
for each brain — while both share the single Godot connection (one physical
game, one step() call per timestep, moving both characters at once).

Usage:
  1. venv\\Scripts\\python.exe train_dual.py
  2. Press Play (F5) in Godot.

Progress is saved every ROLLOUT_STEPS-sized update to brain_hider.zip and
brain_seeker.zip, and resumed automatically next time you run this script
(even after a PC restart) — same idea as before, just for two models now.
"""

import os

import numpy as np
import torch as th
from godot_rl.core.godot_env import GodotEnv
from godot_rl.wrappers.stable_baselines_wrapper import StableBaselinesGodotEnv
from stable_baselines3 import PPO
from stable_baselines3.common.utils import configure_logger, obs_as_tensor
from stable_baselines3.common.vec_env import DummyVecEnv
import gymnasium as gym

GodotEnv.DEFAULT_TIMEOUT = 300

PORT = 11008
N_STEPS = 512  # taille d'un "rollout" avant chaque mise à jour des deux cerveaux
BATCH_SIZE = 64
LEARNING_RATE = 3e-4
TOTAL_TIMESTEPS = 2_000_000
SAVE_EVERY_ROLLOUTS = 5  # sauvegarde tous les 5 rollouts (~2560 pas)
HIDER_INDEX = 0
SEEKER_INDEX = 1

HIDER_SAVE_PATH = "brain_hider"
SEEKER_SAVE_PATH = "brain_seeker"


class _SpaceOnlyEnv(gym.Env):
	"""Environnement factice : sert uniquement à donner à PPO les bonnes formes
	d'observation/action pour construire son réseau et son buffer. On ne
	l'utilise jamais réellement pour avancer une partie (Godot s'en charge)."""

	def __init__(self, observation_space, action_space):
		super().__init__()
		self.observation_space = observation_space
		self.action_space = action_space

	def reset(self, *, seed=None, options=None):
		return self.observation_space.sample(), {}

	def step(self, action):
		return self.observation_space.sample(), 0.0, False, False, {}


def make_solo_env(obs_space, act_space):
	return DummyVecEnv([lambda: _SpaceOnlyEnv(obs_space, act_space)])


def slice_obs(obs_dict, idx):
	return {k: v[idx:idx + 1] for k, v in obs_dict.items()}


def load_or_create(save_path, solo_env, tb_log_dir, tb_log_name, ent_coef):
	final_path = f"{save_path}.zip"
	if os.path.exists(final_path):
		print(f"Existing model found ({final_path}) — resuming.")
		model = PPO.load(final_path, env=solo_env, tensorboard_log=tb_log_dir)
		# .load() restores the ent_coef that was saved with the model — force our
		# new value so a resumed model actually gets the exploration boost too.
		model.ent_coef = ent_coef
	else:
		print(f"No existing model at {final_path} — starting fresh.")
		model = PPO(
			"MultiInputPolicy",
			solo_env,
			n_steps=N_STEPS,
			batch_size=BATCH_SIZE,
			learning_rate=LEARNING_RATE,
			ent_coef=ent_coef,
			tensorboard_log=tb_log_dir,
			verbose=0,
		)
	# model.learn() would normally set this up; we drive training manually,
	# so we configure the logger ourselves (needed by model.train() itself).
	model.set_logger(configure_logger(model.verbose, tb_log_dir, tb_log_name, reset_num_timesteps=False))
	return model


class EpisodeTracker:
	"""Reproduit ce que fait VecMonitor (suivi récompense/longueur de manche),
	à la main puisqu'on ne passe pas par le step() standard de SB3 ici."""

	def __init__(self):
		self.reward_accum = 0.0
		self.len_accum = 0
		self.recent_rewards = []
		self.recent_lengths = []

	def step(self, reward, done):
		self.reward_accum += reward
		self.len_accum += 1
		if done:
			self.recent_rewards.append(self.reward_accum)
			self.recent_lengths.append(self.len_accum)
			self.recent_rewards = self.recent_rewards[-100:]
			self.recent_lengths = self.recent_lengths[-100:]
			self.reward_accum = 0.0
			self.len_accum = 0

	def log(self, model):
		if self.recent_rewards:
			model.logger.record("rollout/ep_rew_mean", float(np.mean(self.recent_rewards)))
			model.logger.record("rollout/ep_len_mean", float(np.mean(self.recent_lengths)))


if __name__ == "__main__":
	raw_env = StableBaselinesGodotEnv(env_path=None, port=PORT)

	solo_env_hider = make_solo_env(raw_env.observation_space, raw_env.action_space)
	solo_env_seeker = make_solo_env(raw_env.observation_space, raw_env.action_space)

	# ent_coef pousse la politique à rester plus exploratoire (moins figée sur
	# une seule stratégie) ; plus haut pour le seeker qui montrait une entropie
	# anormalement basse (comportement répétitif, ex: tourner en rond).
	model_hider = load_or_create(HIDER_SAVE_PATH, solo_env_hider, "./tensorboard_logs_dual/hider/", "PPO", ent_coef=0.01)
	model_seeker = load_or_create(SEEKER_SAVE_PATH, solo_env_seeker, "./tensorboard_logs_dual/seeker/", "PPO", ent_coef=0.03)

	# Chauffe CUDA AVANT que le jeu se connecte : le premier passage GPU (JIT
	# des kernels, allocations) peut geler la session s'il tombe pendant que
	# la fenetre du jeu rend sur la meme carte (TDR WDDM sur GTX 10xx).
	if th.cuda.is_available():
		print("CUDA detected — warming up GPU before the game connects...")
		for name, m in (("hider", model_hider), ("seeker", model_seeker)):
			obs_sample = {k: v[None] for k, v in m.observation_space.sample().items()}
			with th.no_grad():
				m.policy(obs_as_tensor(obs_sample, m.device))
		print("GPU warm-up done.")

	tracker_hider = EpisodeTracker()
	tracker_seeker = EpisodeTracker()

	print(f"Hider already trained: {model_hider.num_timesteps} steps.")
	print(f"Seeker already trained: {model_seeker.num_timesteps} steps.")
	print("Waiting for the Godot game to connect (open the project and press F5)...")

	obs = raw_env.reset()
	last_obs_h = slice_obs(obs, HIDER_INDEX)
	last_obs_s = slice_obs(obs, SEEKER_INDEX)
	last_ep_start_h = np.array([True])
	last_ep_start_s = np.array([True])

	rollout_count = 0

	try:
		while max(model_hider.num_timesteps, model_seeker.num_timesteps) < TOTAL_TIMESTEPS:
			model_hider.policy.set_training_mode(False)
			model_seeker.policy.set_training_mode(False)
			model_hider.rollout_buffer.reset()
			model_seeker.rollout_buffer.reset()

			for _ in range(N_STEPS):
				with th.no_grad():
					actions_h, values_h, log_probs_h = model_hider.policy(obs_as_tensor(last_obs_h, model_hider.device))
					actions_s, values_s, log_probs_s = model_seeker.policy(obs_as_tensor(last_obs_s, model_seeker.device))

				# actions_*_np shape: (1, 2) -> [move, interact] par agent, puisque
				# l'espace d'action Godot expose maintenant deux composantes.
				actions_h_np = actions_h.cpu().numpy().astype(np.int64)
				actions_s_np = actions_s.cpu().numpy().astype(np.int64)

				# forme attendue par le connecteur Godot : (nb_agents, nb_composantes_action) = (2, 2)
				joint_action = np.concatenate([actions_h_np.reshape(1, -1), actions_s_np.reshape(1, -1)], axis=0)
				new_obs, rewards, dones, infos = raw_env.step(joint_action)

				new_obs_h = slice_obs(new_obs, HIDER_INDEX)
				new_obs_s = slice_obs(new_obs, SEEKER_INDEX)
				reward_h = np.array([rewards[HIDER_INDEX]], dtype=np.float32)
				reward_s = np.array([rewards[SEEKER_INDEX]], dtype=np.float32)
				done_h = np.array([bool(dones[HIDER_INDEX])])
				done_s = np.array([bool(dones[SEEKER_INDEX])])

				# MultiDiscrete : pas de reshape(-1, 1), la forme (n_envs=1, 2) est déjà correcte.
				model_hider.rollout_buffer.add(
					last_obs_h, actions_h_np, reward_h, last_ep_start_h, values_h, log_probs_h
				)
				model_seeker.rollout_buffer.add(
					last_obs_s, actions_s_np, reward_s, last_ep_start_s, values_s, log_probs_s
				)

				tracker_hider.step(reward_h[0], done_h[0])
				tracker_seeker.step(reward_s[0], done_s[0])

				model_hider.num_timesteps += 1
				model_seeker.num_timesteps += 1

				last_obs_h, last_obs_s = new_obs_h, new_obs_s
				last_ep_start_h, last_ep_start_s = done_h, done_s

			with th.no_grad():
				last_values_h = model_hider.policy.predict_values(obs_as_tensor(last_obs_h, model_hider.device))
				last_values_s = model_seeker.policy.predict_values(obs_as_tensor(last_obs_s, model_seeker.device))
			model_hider.rollout_buffer.compute_returns_and_advantage(last_values=last_values_h, dones=last_ep_start_h)
			model_seeker.rollout_buffer.compute_returns_and_advantage(last_values=last_values_s, dones=last_ep_start_s)

			model_hider._update_current_progress_remaining(model_hider.num_timesteps, TOTAL_TIMESTEPS)
			model_seeker._update_current_progress_remaining(model_seeker.num_timesteps, TOTAL_TIMESTEPS)

			model_hider.train()
			model_seeker.train()

			tracker_hider.log(model_hider)
			tracker_seeker.log(model_seeker)
			model_hider.logger.record("time/total_timesteps", model_hider.num_timesteps)
			model_seeker.logger.record("time/total_timesteps", model_seeker.num_timesteps)
			model_hider.logger.dump(step=model_hider.num_timesteps)
			model_seeker.logger.dump(step=model_seeker.num_timesteps)

			rollout_count += 1
			print(
				f"Rollout {rollout_count} — hider: {model_hider.num_timesteps} steps "
				f"(ep_rew_mean={np.mean(tracker_hider.recent_rewards) if tracker_hider.recent_rewards else float('nan'):.2f}), "
				f"seeker: {model_seeker.num_timesteps} steps "
				f"(ep_rew_mean={np.mean(tracker_seeker.recent_rewards) if tracker_seeker.recent_rewards else float('nan'):.2f})"
			)

			if rollout_count % SAVE_EVERY_ROLLOUTS == 0:
				model_hider.save(HIDER_SAVE_PATH)
				model_seeker.save(SEEKER_SAVE_PATH)
				print(f"Checkpoint saved: {HIDER_SAVE_PATH}.zip, {SEEKER_SAVE_PATH}.zip")

	except KeyboardInterrupt:
		print("Training interrupted manually, saving...")
	finally:
		model_hider.save(HIDER_SAVE_PATH)
		model_seeker.save(SEEKER_SAVE_PATH)
		print(f"Saved: {HIDER_SAVE_PATH}.zip ({model_hider.num_timesteps} steps), "
			f"{SEEKER_SAVE_PATH}.zip ({model_seeker.num_timesteps} steps)")
		raw_env.close()
