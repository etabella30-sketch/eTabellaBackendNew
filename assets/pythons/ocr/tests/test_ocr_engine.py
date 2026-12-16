"""OCR engines: PP-OCRv6 small (default, through OCRmyPDF 17.15's RapidOCR reader and text renderer) and Tesseract
(quick choice and fallback). Each turns one page image into a text-only PDF page the size of the image."""
import os
import shutil
import sys

import fitz
import pytest
from PIL import Image

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import fixtures as fx  # noqa: E402
from ocr_engine import EngineSpec, PpOcrEngine, TesseractEngine, make_engine, render_page  # noqa: E402

NUMBERS = ('2026-12-16', '1,234.56', 'C-12', '14.3', 'R-176')


def found(text, wanted):
    have = set(text.split())
    return sum(1 for w in wanted if w in have) / len(wanted)


@pytest.fixture(scope='module')
def ppocr():
    return PpOcrEngine()


@pytest.fixture
def scan_png(tmp_path):
    doc = fitz.open()
    page = fx.scan_page(doc, rotate=270)
    png = render_page(page, 300, tmp_path / 'p00001.png')
    doc.close()
    return png


def test_render_page_draws_the_page_upright_at_the_asked_resolution(tmp_path):
    doc = fitz.open()
    page = fx.scan_page(doc, rotate=270)   # stored sideways, displayed portrait
    png = render_page(page, 300, tmp_path / 'p.png')
    with Image.open(png) as im:
        assert im.mode == 'L'
        # PyMuPDF rounds the page box outwards (842 pt * 300 / 72 = 3508.3 -> 3509 px): allow 1 px
        assert abs(im.size[0] - page.rect.width * 300 / 72) <= 1
        assert abs(im.size[1] - page.rect.height * 300 / 72) <= 1
        assert im.size[1] > im.size[0]
        assert round(im.info['dpi'][0]) == 300
    doc.close()


def test_ppocr_reads_a_scanned_page(tmp_path, ppocr, scan_png):
    res = ppocr.ocr(scan_png, 300, tmp_path / 'p00001.pdf')
    assert res.engine == 'ppocrv6-small'
    assert found(res.text, fx.words_of()) >= 0.9
    assert found(res.text, NUMBERS) >= 0.8
    assert res.words >= 15
    assert 80 <= res.confidence <= 100
    assert res.seconds > 0


def test_ppocr_text_layer_matches_the_image_and_is_searchable(tmp_path, ppocr, scan_png):
    res = ppocr.ocr(scan_png, 300, tmp_path / 'p00001.pdf')
    with Image.open(scan_png) as im:
        w, h = im.size
    with fitz.open(str(res.text_pdf)) as t:
        assert t.page_count == 1
        assert abs(t[0].rect.width - w * 72 / 300) < 0.5
        assert abs(t[0].rect.height - h * 72 / 300) < 0.5
        assert 'Invoice' in t[0].get_text()


def test_ppocr_on_an_empty_image_gives_no_layer(tmp_path, ppocr):
    png = tmp_path / 'white.png'
    Image.new('L', (1240, 1754), 255).save(png, dpi=(150, 150))
    res = ppocr.ocr(png, 150, tmp_path / 'white.pdf')
    assert res.words == 0
    assert res.text.strip() == ''
    assert res.text_pdf is None
    assert res.confidence is None


@pytest.mark.parametrize('languages', [('xx',), ('ara', 'hin')])
def test_languages_ppocr_cannot_read_together_are_refused(languages):
    with pytest.raises(ValueError):
        PpOcrEngine(languages=languages)


def test_make_engine_keeps_one_engine_per_setting():
    spec = EngineSpec('ppocr')
    assert make_engine(spec) is make_engine(EngineSpec('ppocr'))


def test_unknown_engine_is_refused():
    with pytest.raises(ValueError):
        make_engine(EngineSpec('gpu-magic'))


@pytest.mark.skipif(shutil.which('tesseract') is None, reason='tesseract is not installed here')
def test_tesseract_reads_a_scanned_page(tmp_path, scan_png):
    res = TesseractEngine().ocr(scan_png, 300, tmp_path / 'p00001.pdf')
    assert res.engine == 'tesseract-fast'
    assert found(res.text, fx.words_of()) >= 0.8
    with fitz.open(str(res.text_pdf)) as t:
        assert 'Invoice' in t[0].get_text()


def test_warm_up_reads_a_made_up_page_with_text_through_the_same_path_as_a_real_page(monkeypatch):
    # measured on 46.202 (2026-12-16): a reading process's first page took 12 s and the next ones 5.5 s; loading the
    # models alone (a blank image) did not help, because text recognition first runs on a page that has text
    eng = PpOcrEngine()
    calls = []

    def fake_ocr(image_path, dpi, out_pdf):
        with Image.open(image_path) as img:
            lo, hi = img.convert('L').getextrema()
            calls.append((dpi, img.size, lo < 100 and hi > 200))
        return None

    monkeypatch.setattr(eng, 'ocr', fake_ocr)
    eng.warm_up()
    assert len(calls) == 1
    dpi, (w, h), has_text = calls[0]
    assert dpi == 300 and has_text
    assert 2400 <= w <= 2600 and 3400 <= h <= 3600          # an A4 page at 300 dpi, the size real pages are read at
