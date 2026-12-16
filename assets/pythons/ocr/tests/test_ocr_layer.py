"""Laying an invisible text layer over a page, including pages stored sideways (/Rotate).

Phase 0 (12-16) found that PyMuPDF's show_pdf_page alone puts the layer of a /Rotate 90/270 page in the wrong place:
20-60% of its characters were then lost on extraction. These tests use no OCR engine: the text layer is drawn here,
so they check only the geometry.
"""
import os
import sys

import fitz
import pytest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import fixtures as fx  # noqa: E402
from ocr_layer import graft_text_layer  # noqa: E402

WORDS = [(72, 120, 'alpha'), (300, 400, 'bravo'), (100, 700, 'charlie'), (450, 780, 'delta')]


def text_layer(path, width, height, words=WORDS):
    """A text-only page the size of the displayed page image, like an OCR engine writes."""
    d = fitz.open()
    p = d.new_page(width=width, height=height)
    for x, y, w in words:
        p.insert_text((x, y), w, fontsize=12, render_mode=3)
    d.save(str(path))
    d.close()
    return path


@pytest.mark.parametrize('rotate', [0, 90, 180, 270])
def test_every_word_reads_back_in_the_right_place(tmp_path, rotate):
    doc = fitz.open()
    page = fx.scan_page(doc, rotate=rotate)
    layer = text_layer(tmp_path / 'layer.pdf', page.rect.width, page.rect.height)  # displayed (upright) size
    with fitz.open(str(layer)) as t:
        truth = {w[4]: fitz.Rect(w[:4]) for w in t[0].get_text('words')}  # where each word sits upright
    graft_text_layer(page, layer)
    data = doc.tobytes()
    doc.close()

    with fitz.open(stream=data) as out:
        page = out[0]
        # get_text gives unrotated coordinates; rotation_matrix turns them into the displayed (upright) page
        found = {w[4]: fitz.Rect(w[:4]) * page.rotation_matrix for w in page.get_text('words')}
    assert set(found) == set(truth)
    for word, want in truth.items():
        got = found[word]
        assert max(abs(got.x0 - want.x0), abs(got.y0 - want.y0), abs(got.x1 - want.x1), abs(got.y1 - want.y1)) < 3, \
            (rotate, word, got, want)


def test_invisible_layer_does_not_change_how_the_page_looks(tmp_path):
    doc = fitz.open()
    page = fx.scan_page(doc, rotate=270)
    before = page.get_pixmap(dpi=50).samples
    graft_text_layer(page, text_layer(tmp_path / 'layer.pdf', page.rect.width, page.rect.height))
    assert page.get_pixmap(dpi=50).samples == before
    doc.close()


def test_layer_on_a_page_that_already_has_text_keeps_that_text(tmp_path):
    doc = fitz.open()
    page = fx.scan_page(doc, stamp='Page 9')
    graft_text_layer(page, text_layer(tmp_path / 'layer.pdf', page.rect.width, page.rect.height))
    words = {w[4] for w in page.get_text('words')}
    assert {'Page', '9', 'alpha', 'delta'} <= words
    doc.close()


def test_a_layer_that_is_not_a_pdf_is_refused(tmp_path):
    bad = tmp_path / 'not-a-pdf.pdf'
    bad.write_bytes(b'not a pdf')
    doc = fitz.open()
    page = fx.scan_page(doc)
    with pytest.raises(ValueError):
        graft_text_layer(page, bad)
    doc.close()
