"""Which pages of a PDF need OCR, and the page range a user typed ("3-7, 12").

The page check is our own, not OCRmyPDF's skip mode: 98% of the scanned pages sampled from eTabella carry a short
stamp (a page or bates number) as real text, and skip mode then leaves the whole scan unread (Phase 0, 12-16).
"""
import re
from dataclasses import dataclass

#: A page with at least this many characters of text is treated as having real text.
MIN_TEXT_CHARS = 30
#: Share of the page an image must cover for the page to count as a scan.
SCAN_IMAGE_COVER = 0.3
#: A page with real text over an image this large already has an OCR layer.
MIXED_IMAGE_COVER = 0.6


@dataclass(frozen=True)
class PageInfo:
    kind: str           # 'text' | 'scan' | 'mixed' | 'blank' | 'sparse'
    chars: int          # characters of text already on the page (spaces left out)
    image_cover: float  # 0..1 share of the page covered by images


def classify_page(page):
    """Sort a PyMuPDF page into text / scan / mixed / blank / sparse."""
    chars = len(''.join(page.get_text('text').split()))
    area = abs(page.rect) or 1.0
    cover = 0.0
    try:
        for info in page.get_image_info():
            r = page.rect & info['bbox']
            if not r.is_empty:
                cover += abs(r)
    except Exception:  # a broken image entry must not stop the page check
        pass
    cover = min(1.0, cover / area)
    if chars >= MIN_TEXT_CHARS and cover >= MIXED_IMAGE_COVER:
        kind = 'mixed'
    elif chars >= MIN_TEXT_CHARS:
        kind = 'text'
    elif cover >= SCAN_IMAGE_COVER:
        kind = 'scan'
    elif chars == 0:
        try:
            kind = 'blank' if not page.get_drawings() else 'sparse'
        except Exception:
            kind = 'sparse'
    else:
        kind = 'sparse'
    return PageInfo(kind, chars, round(cover, 3))


def needs_ocr(kind):
    """Only scans are read. Born-digital text is exact; a mixed page keeps its existing OCR layer (redoing it means
    removing old invisible text, which could take stamps with it: Phase 3)."""
    return kind == 'scan'


_RANGE_PART = re.compile(r'^(\d+)(?:\s*[-–]\s*(\d+))?$')


def parse_page_range(text, page_count):
    """'3-7, 12' -> [2, 3, 4, 5, 6, 11] (0-based, sorted, no duplicates). Empty or None means every page.

    Raises ValueError with a short reason for anything else, so the dialog can show it."""
    if text is None or not str(text).strip():
        return list(range(page_count))
    pages = set()
    for part in str(text).split(','):
        part = part.strip()
        m = _RANGE_PART.match(part)
        if not m:
            raise ValueError(f'"{part}" is not a page or a range like 3-7')
        first = int(m.group(1))
        last = int(m.group(2)) if m.group(2) else first
        if first < 1 or last > page_count:
            raise ValueError(f'"{part}" is outside pages 1-{page_count}')
        if last < first:
            raise ValueError(f'"{part}" runs backwards')
        pages.update(range(first - 1, last))
    return sorted(pages)
