"""The pm2 config of the OCR worker (P2, 2026-12-16): pm2's default stop time (1.6 s) killed pages mid-way, so a
restart lost the file in hand; a name made from the process id meant a restarted worker did not know its own file."""
import re
from pathlib import Path

CONFIG = Path(__file__).resolve().parent.parent / 'ocr-worker.pm2.config.js'


def text():
    """The config itself, without its comment lines (they name the old app and where the secrets go)."""
    lines = CONFIG.read_text(encoding='utf-8').splitlines()
    return '\n'.join(l for l in lines if not l.lstrip().startswith('//'))


def test_pm2_waits_a_minute_so_the_pages_in_hand_are_finished_and_kept():
    m = re.search(r'kill_timeout:\s*(\d+)', text())
    assert m and int(m.group(1)) >= 60000


def test_the_worker_has_one_fixed_name_and_runs_once():
    t = text()
    assert re.search(r"OCR_WORKER_ID:\s*'[a-z0-9-]{3,}'", t)
    assert re.search(r'instances:\s*1\b', t) and "exec_mode: 'fork'" in t


def test_the_worker_is_a_new_app_and_never_the_old_one():
    t = text()
    assert "name: 'ocr-worker'" in t and "name: 'ocr'," not in t
    assert 'ocrProcess' not in t and 'main.py' not in t


def test_no_secret_is_written_in_the_config():
    t = text().lower()
    for word in ('password', 'secret', 'do_spaces_key', 'ocr_db_dsn', 'postgres://', 'postgresql://'):
        assert word not in t, word


def test_the_interpreter_path_does_not_depend_on_the_folder_pm2_runs_in():
    """pm2 checks the interpreter with path.resolve(), against the folder pm2 itself was started from. After a reboot
    pm2 brings its apps back from another folder, so './venv/bin/python' would be 'NOT AVAILABLE' and the worker
    would not come back. The path is built from this file's own folder (found installing on 46.202, 2026-12-16)."""
    t = text()
    line = next((l.strip() for l in t.splitlines() if l.strip().startswith('interpreter:')), None)
    assert line, 'no interpreter in the config'
    value = line[len('interpreter:'):].strip().rstrip(',').strip()
    assert re.fullmatch(r"path\.join\(__dirname,\s*'venv',\s*'bin',\s*'python'\)", value), value
    assert "const path = require('path');" in t
