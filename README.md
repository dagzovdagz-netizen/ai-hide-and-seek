# AI Hide and Seek

Two AI agents learn hide-and-seek **from scratch, live in front of you** — a Godot 4 arena where a hider and a seeker train against each other in real time with reinforcement learning (PPO).

No scripted behaviors: both agents start with random actions and improve purely from rewards. The hider learns to avoid being seen, the seeker learns to find the hider.

![Preview](Preview.png)

## How it works

- Two **separate brains** are trained at the same time, each learning to counter the other — a self-play arms race (see `train_dual.py`, which drives PPO's rollout/train cycle manually for two policies over one Godot connection).
- Training runs **live inside the game window**: press play, click a speed button (x1 to x32), and watch the agents get smarter.
- A **headless fast mode** reaches ~136 steps/second (limited by the Python↔Godot TCP round-trip).
- Progress is saved automatically every few rollouts to `brain_hider.zip` / `brain_seeker.zip` and resumed on the next launch.

## What's included

- Full Godot 4.7 source (`src/`): arena, maze walls, props, ladders, vision cone, reward shaping, HUD with live speed buttons
- Python training pipeline: Stable Baselines 3 (PPO), PyTorch, godot-rl plugin (`addons/`)
- Two pre-trained brains (~90k steps each, hider + seeker)
- TensorBoard support (`tensorboard_logs_dual/`)

## Requirements

- Windows
- Godot 4.7 (GL Compatibility renderer)
- Python 3.12 with the `venv/` environment (PyTorch + Stable Baselines 3 + godot-rl)
- An NVIDIA GPU for training (optional but recommended)

## How to run

### Quick start (visible training)

Double-click **`train_dual_gpu_visible.bat`** — it starts the Python server, waits for the port, then launches the game automatically. No editor needed.

### From the Godot editor

1. Start the server: double-click `train_dual_gpu.bat` (or run `venv\Scripts\python.exe train_dual.py`)
2. Open the project in Godot 4.7 and press **F5**
3. The game connects to the Python server and training starts

### Headless fast mode

Double-click **`train_dual_gpu_fast.bat`** — no window, ~136 steps/second.

## Speed buttons

In-game buttons control the simulation speed: x1, x2, x4, x8, x16, x32 (and experimental x64+).

- x1: ~7.5 decisions/s · x2: 15/s · x4: 30/s · x8: 30/s · x16: 30/s (network round-trip limit)
- Visual speed multiplies up to ~x16; beyond that the Python↔Godot round-trip (~7 ms per decision) caps the effective rate.

## Training notes (important)

- **GTX 10xx / Pascal GPUs**: PyTorch dropped Pascal support in recent builds. Use `torch 2.7.1+cu128` (the version pinned in this repo's `venv`). Newer builds (2.11+) have no `sm_61` kernels and will not run on a GTX 1080.
- **PYTHONPATH pitfall**: if you launch training from a shell that has `PYTHONPATH` pointing at another Python environment, `import numpy` can pick up an incompatible build and crash. The `.bat` launchers clear `PYTHONPATH` for this reason.
- The physics tick rate stays at 60 ticks/game-second at every speed setting (motion identical to x1); `Engine.time_scale` provides the visual speedup, and `action_repeat` scales with speed to stay within the network budget.

## Project structure

```
src/                    Game source (Main.gd, Agent.gd, AgentController.gd, scenes)
addons/godot_rl_agents  godot-rl plugin (TCP bridge between Godot and Python)
train_dual.py           Dual-brain training (hider + seeker, self-play)
train_dual_gpu*.bat     Launchers (visible / fast / editor-assisted)
brain_hider.zip         Trained hider brain
brain_seeker.zip        Trained seeker brain
checkpoints/            Periodic training checkpoints (gitignored)
tensorboard_logs_dual/  TensorBoard logs per brain (gitignored)
```

## Status

This was a learning project — it works and trains, but the 3D assets are placeholder boxes and the reward design is basic. Free to use, modify, and take over.

## Credits

- [godot-rl](https://github.com/edbeeching/godot_rl_agents) plugin (see `addons/godot_rl_agents/License.txt`)
- Kenney character models (see `src/assets/characters/KENNEY_LICENSE.txt`)
