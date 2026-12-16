"""Lay an invisible OCR text layer over a page without touching what the page shows.

The text layer is a one-page PDF the size of the upright page image (what an OCR engine writes). PyMuPDF's
show_pdf_page copies it onto the page through a small wrapper form; on its own that puts the layer of a page stored
sideways (/Rotate 90 or 270) in the wrong place, and 20-60% of its characters are lost when the text is read back
(Phase 0, 12-16). So the wrapper's Matrix and BBox are replaced with OCRmyPDF's text-layer matrix
(ocrmypdf._graft._build_text_layer_ctm): centre the layer, turn it back by the page rotation, scale it to the media
box and move it to the media box origin.
"""
import re

import fitz


def layer_matrix(page, layer_width, layer_height):
    """Matrix that maps the upright text layer onto `page`'s unrotated media box."""
    mb = page.mediabox
    wp, hp = mb.width, mb.height
    wt, ht = layer_width, layer_height
    turn = (0 - page.rotation) % 360
    m = fitz.Matrix(1, 0, 0, 1, -wt / 2, -ht / 2) * fitz.Matrix((-turn) % 360)
    if turn in (90, 270):
        wt, ht = ht, wt
    return (m * fitz.Matrix(wp / wt, hp / ht) * fitz.Matrix(1, 0, 0, 1, wp / 2, hp / 2)
            * fitz.Matrix(1, 0, 0, 1, mb.x0, mb.y0))


def _xobject_refs(doc, page):
    kind, val = doc.xref_get_key(page.xref, 'Resources/XObject')
    if kind == 'xref':
        val = doc.xref_object(int(val.split()[0]), compressed=True)
    return {name: int(x) for name, x in re.findall(r'/([^\s/<>\[\]()]+)\s*(\d+)\s+0\s+R', val or '')}


def graft_text_layer(page, layer_pdf):
    """Draw page 1 of `layer_pdf` (invisible text) over `page`, rotation-safe.

    Raises ValueError if the layer is not a readable one-page PDF, RuntimeError if the layer cannot be placed."""
    try:
        layer = fitz.open(str(layer_pdf))
    except Exception as exc:
        raise ValueError(f'text layer is not a PDF: {exc}') from exc
    try:
        if layer.page_count != 1 or not layer.is_pdf:
            raise ValueError(f'text layer must be a one-page PDF (has {layer.page_count} pages)')
        wt, ht = layer[0].mediabox.width, layer[0].mediabox.height
        doc = page.parent
        before = _xobject_refs(doc, page)
        inner = page.show_pdf_page(page.rect, layer, 0, overlay=True)
    finally:
        layer.close()
    added = {n: x for n, x in _xobject_refs(doc, page).items() if n not in before}
    wrappers = [x for x in added.values()
                if doc.xref_get_key(x, 'Resources/XObject/fullpage')[1] == f'{inner} 0 R']
    if len(wrappers) != 1:
        raise RuntimeError(f'text layer wrapper not found ({len(wrappers)} candidates)')
    doc.xref_set_key(wrappers[0], 'Matrix', '[%g %g %g %g %g %g]' % tuple(layer_matrix(page, wt, ht)))
    doc.xref_set_key(wrappers[0], 'BBox', '[0 0 %g %g]' % (wt, ht))
