"""Synthetic PDFs for the OCR worker tests. No client data: every page is drawn here.

scan_page() draws the lines as a born-digital page, renders it to a grey image and stores only the image, like a
scanner does. With rotate=90/180/270 the image is stored turned and the page's /Rotate turns it back upright,
the way 4 in 10 real scans are stored (Phase 0, 12-16).
"""
import io

import fitz
from PIL import Image

LINES = (
    'Invoice 2026-12-16 total 1,234.56 EUR',
    'Witness statement of the claimant page 7',
    'Exhibit C-12 refers to clause 14.3 and R-176',
)


def words_of(lines=LINES):
    return [w for line in lines for w in line.split()]


def text_page(doc, lines=LINES):
    page = doc.new_page(width=595, height=842)
    y = 120
    for line in lines:
        page.insert_text((72, y), line, fontsize=16)
        y += 40
    return page


def render_lines(lines=LINES, dpi=200):
    tmp = fitz.open()
    pix = text_page(tmp, lines).get_pixmap(dpi=dpi, colorspace=fitz.csGRAY)
    tmp.close()
    return Image.frombytes('L', (pix.width, pix.height), pix.samples)


def scan_page(doc, lines=LINES, rotate=0, stamp=None, dpi=200, invisible_text=None):
    """An image-only page that shows `lines` upright when displayed."""
    img = render_lines(lines, dpi)
    stored = {0: img,
              90: img.rotate(90, expand=True),     # stored turned left; /Rotate 90 turns it right again
              180: img.rotate(180),
              270: img.rotate(-90, expand=True)}[rotate]  # stored turned right; /Rotate 270 turns it back
    page = doc.new_page(width=stored.size[0] * 72 / dpi, height=stored.size[1] * 72 / dpi)
    buf = io.BytesIO()
    stored.save(buf, format='PNG')
    page.insert_image(page.rect, stream=buf.getvalue())
    if rotate:
        page.set_rotation(rotate)
    if stamp:
        page.insert_text((12, 20), stamp, fontsize=8)  # a bates number / page stamp: real text, under 30 characters
    if invisible_text:
        page.insert_text((40, 60), invisible_text, fontsize=10, render_mode=3)  # an old OCR layer
    return page


def blank_page(doc):
    return doc.new_page(width=595, height=842)


def save(doc, path):
    doc.save(str(path))
    doc.close()
    return path


def sample_pdf(path):
    """4 pages: born-digital text, scan with a stamp, scan stored sideways (/Rotate 270), blank."""
    doc = fitz.open()
    text_page(doc)
    scan_page(doc, stamp='Page 2')
    scan_page(doc, rotate=270)
    blank_page(doc)
    return save(doc, path)
