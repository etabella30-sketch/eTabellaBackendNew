"""Page check (which pages need OCR) and page-range parsing."""
import os
import sys

import fitz
import pytest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import fixtures as fx  # noqa: E402
from ocr_pages import classify_page, needs_ocr, parse_page_range  # noqa: E402


@pytest.fixture
def doc():
    d = fitz.open()
    yield d
    d.close()


def test_born_digital_page_is_text(doc):
    assert classify_page(fx.text_page(doc)).kind == 'text'


def test_image_only_page_is_scan(doc):
    info = classify_page(fx.scan_page(doc))
    assert info.kind == 'scan'
    assert info.chars == 0
    assert info.image_cover > 0.95


def test_scan_with_a_page_stamp_is_still_scan(doc):
    # 98% of real scanned pages carry a stamp; OCRmyPDF's skip mode then skipped them (Phase 0)
    info = classify_page(fx.scan_page(doc, stamp='Page 12'))
    assert info.kind == 'scan'
    assert 0 < info.chars < 30


def test_sideways_scan_is_scan(doc):
    assert classify_page(fx.scan_page(doc, rotate=270)).kind == 'scan'


def test_empty_page_is_blank(doc):
    assert classify_page(fx.blank_page(doc)).kind == 'blank'


def test_scan_with_old_ocr_layer_is_mixed(doc):
    page = fx.scan_page(doc, invisible_text='An earlier OCR text layer over the whole scanned page image')
    assert classify_page(page).kind == 'mixed'


@pytest.mark.parametrize('kind,expected', [
    ('scan', True),
    ('text', False),    # born-digital text is exact: never replaced
    ('blank', False),
    ('sparse', False),
    ('mixed', False),   # keeps its existing OCR layer (redo = Phase 3: removing old invisible text could hit stamps)
])
def test_needs_ocr(kind, expected):
    assert needs_ocr(kind) is expected


def test_page_range_mixed_list():
    assert parse_page_range('3-7, 12', 20) == [2, 3, 4, 5, 6, 11]


@pytest.mark.parametrize('text', [None, '', '   '])
def test_empty_page_range_means_all_pages(text):
    assert parse_page_range(text, 4) == [0, 1, 2, 3]


def test_page_range_removes_duplicates_and_sorts():
    assert parse_page_range('2, 2, 1-2', 5) == [0, 1]


def test_page_range_accepts_spaces_and_en_dash():
    assert parse_page_range(' 1 – 3 ,5', 5) == [0, 1, 2, 4]


@pytest.mark.parametrize('text', ['7-3', '0', '21', '1-21', 'a', '1-', '-3', '1,,2', '2.5'])
def test_bad_page_range_is_refused(text):
    with pytest.raises(ValueError):
        parse_page_range(text, 20)
