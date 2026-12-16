"""Every package the worker imports is pinned in requirements.txt (2026-12-16: psycopg2 and boto3 were missing, so
a clean install from requirements.txt could not connect to the database or the storage)."""
import ast
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
# what to install for each name the worker imports
PROVIDER = {'fitz': 'pymupdf', 'PIL': 'pillow', 'psycopg2': 'psycopg2-binary', 'boto3': 'boto3',
            'botocore': 'botocore', 'cv2': 'opencv-python-headless', 'ocrmypdf': 'ocrmypdf'}


def imported():
    names = set()
    for f in HERE.glob('ocr_*.py'):
        for n in ast.walk(ast.parse(f.read_text(encoding='utf-8'))):
            if isinstance(n, ast.Import):
                names |= {a.name.split('.')[0] for a in n.names}
            elif isinstance(n, ast.ImportFrom) and n.level == 0 and n.module:
                names.add(n.module.split('.')[0])
    return {m for m in names if m not in sys.stdlib_module_names and not m.startswith('ocr_')}


def pinned():
    out = {}
    for line in (HERE / 'requirements.txt').read_text(encoding='utf-8').splitlines():
        m = re.match(r'\s*([A-Za-z0-9_.-]+)\s*==\s*([0-9][^\s#]*)', line)
        if m:
            out[m.group(1).lower()] = m.group(2)
    return out


def test_every_imported_package_is_known():
    assert imported() <= set(PROVIDER), sorted(imported() - set(PROVIDER))


def test_every_imported_package_is_pinned_to_one_version():
    have = pinned()
    missing = sorted(PROVIDER[m] for m in imported() if PROVIDER[m] not in have)
    assert not missing, f'add to requirements.txt with ==version: {missing}'


def test_the_two_ocr_engines_stay_pinned():
    have = pinned()
    for name in ('rapidocr', 'onnxruntime', 'ocrmypdf', 'pymupdf'):
        assert name in have, name
