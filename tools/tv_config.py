"""Per-TV settings for the toolkit, kept out of Git.

Values come from environment variables first (TV_HOST, TV_MAC, TV_SSH_HOST_KEY,
TV_SUBNET, FIRETV_HOST), then from tv.config.json in the repository root.
Copy tv.config.example.json to tv.config.json and fill it in for your TV.
"""

from __future__ import annotations

import json
import os
from pathlib import Path

CONFIG_PATH = Path(__file__).resolve().parent.parent / "tv.config.json"
_ENV = {"tv_host": "TV_HOST", "tv_mac": "TV_MAC", "ssh_host_key": "TV_SSH_HOST_KEY",
        "subnet": "TV_SUBNET", "firetv_host": "FIRETV_HOST"}


def _file() -> dict:
    try:
        return json.loads(CONFIG_PATH.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


def get(name: str, default=None):
    env = _ENV.get(name)
    if env and os.environ.get(env):
        return os.environ[env]
    value = _file().get(name)
    return default if value in (None, "") else value
