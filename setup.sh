#!/bin/zsh
# Sets up Python, the models, the CLI, the Claude skill and the app. Safe to run again.
set -euo pipefail
cd "${0:A:h}"
[[ "$PWD" == "$HOME/Developer/transcriber" ]] || { echo "Clone to ~/Developer/transcriber first."; exit 1; }
[[ -d .venv ]] || uv venv --python 3.12 .venv
uv pip install --python .venv/bin/python -r requirements.txt
.venv/bin/python - <<'PY'
from huggingface_hub import snapshot_download
snapshot_download(
    "CohereLabs/cohere-transcribe-2.0",
    revision="e7a14c47621a0b2f905fe22e42f601ac0e218201",
    local_dir="models/cohere-transcribe-2.0",
    ignore_patterns=["assets/*", "tests/*", "fp8*"],
)
snapshot_download(
    "mlx-community/Nemotron-3-Diarization",
    revision="59ed2dbfc1346dcea9d423c71306a3a2499c568f",
    local_dir="models/nemotron-3-diarization",
)
PY
mkdir -p ~/.local/bin ~/.claude/skills/transcribe
install -m 755 bin/transcribe ~/.local/bin/transcribe
install -m 644 skill/SKILL.md ~/.claude/skills/transcribe/SKILL.md
./app/build.sh
