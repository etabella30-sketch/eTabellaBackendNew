"""What the stamp shows (redesigned Pagination dialog, owner prototype 2026-12-15).

jPagination.label: 'tab' (tab reference only, as before), 'exhibit' (exhibit number only) or 'both'; with 'both',
layout 'separate' (two corners), 'single' (one line) or 'stack' (two lines). A long reference is wrapped (wrap) and/or
made smaller down to minFs (shrink); it is never shortened. When it still does not fit, the script exits 3 and writes
nothing, so the file is listed for review (Node: reason 'no-fit').

Run:  python -m unittest assets/pythons/pagination/test_paginate_labels.py   (needs PyMuPDF)
Everything is written under a fresh temp folder; nothing touches storage or a database.
"""
import json
import os
import subprocess
import sys
import tempfile
import unittest

import fitz

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'paginate.py')
BASE = {"bc": "#ffffff00", "fc": "#000000", "cb": "#ffffff00", "fs": "16", "ft": "helv", "isHide": False, "position": "BR"}
LONG = 'CLAIMANT-EXHIBIT-CONSTRUCTION-PROJECT-CORRESPONDENCE-2025-ANNEXURE-00458'
W, H = 595, 842


class Line(object):
    def __init__(self, text, rect, direction, size):
        self.text, self.rect, self.dir, self.size = text, rect, direction, size

    def __repr__(self):
        return 'Line(%r, %r, dir=%r, size=%.1f)' % (self.text, self.rect, self.dir, self.size)


class PaginateLabels(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name
        self.env = dict(os.environ, ROOT_PATH=self.dir + os.sep)
        self.out = os.path.join(self.dir, 'out.pdf')

    def tearDown(self):
        self.tmp.cleanup()

    def run_stamp(self, style=None, pages=1, rotation=0, exhibit=None, refpage=None, extra=None):
        src = os.path.join(self.dir, 'in.pdf')
        doc = fitz.open()
        for _ in range(pages):
            page = doc.new_page(width=W, height=H)
            page.insert_text((72, 100), 'Body text of the document', fontsize=11)
            if rotation:
                page.set_rotation(rotation)
        doc.save(src)
        doc.close()
        if os.path.exists(self.out):
            os.remove(self.out)
        data = {"nID": "t1", "cTab": "A1", "cPath": "doc/x/in.pdf", "cRefpage": refpage or '1-%d' % pages,
                "jPagination": dict(BASE, **(style or {})), "input": src, "output": self.out}
        if exhibit is not None:
            data['cExhibit'] = exhibit
        data.update(extra or {})
        return subprocess.run([sys.executable, SCRIPT, json.dumps(data), 'test'], cwd=self.dir, env=self.env,
                              capture_output=True, text=True, timeout=120)

    def stamp(self, **kw):
        res = self.run_stamp(**kw)
        self.assertEqual(res.returncode, 0, res.stderr + res.stdout)
        return res

    def seen(self, pno=0):
        """The stamp's lines as a reader sees page `pno` (its rotation applied), body text left out.

        get_text gives the unrotated page's coordinates; page.rotation_matrix turns them into what is shown (checked
        against the rendered pixels, 2026-12-15). show_pdf_page is not used: it applies the rotation twice.
        """
        doc = fitz.open(self.out)
        page = doc[pno]
        rot = page.rotation_matrix
        turn = fitz.Matrix(rot.a, rot.b, rot.c, rot.d, 0, 0)
        lines = []
        for block in page.get_text('dict')['blocks']:
            for line in block.get('lines', []):
                text = ''.join(s['text'] for s in line['spans']).strip()
                if text and 'Body text' not in text:
                    d = fitz.Point(line['dir']) * turn
                    lines.append(Line(text, (fitz.Rect(line['bbox']) * rot).normalize(),
                                      (round(d.x, 3) + 0.0, round(d.y, 3) + 0.0), line['spans'][0]['size']))
        drawings = page.get_drawings()
        size = (page.rect.width, page.rect.height)
        doc.close()
        return lines, drawings, size

    def corner_of(self, rect, size):
        w, h = size
        cy = (rect.y0 + rect.y1) / 2
        cx = (rect.x0 + rect.x1) / 2
        return ('T' if cy < h / 2 else 'B') + ('L' if cx < w / 2 else 'R')

    # ---- tab reference only: as before -------------------------------------------------------------------------

    def test_tab_only_and_older_settings_stamp_the_same_as_before(self):
        self.stamp(style={'label': 'tab'})
        tab_lines, _, _ = self.seen()
        self.stamp(style={})
        old_lines, _, size = self.seen()
        self.assertEqual([l.text for l in tab_lines], ['A1-1'])
        self.assertEqual([l.text for l in old_lines], ['A1-1'])
        self.assertEqual(tab_lines[0].rect, old_lines[0].rect)
        self.assertEqual(self.corner_of(old_lines[0].rect, size), 'BR')

    def test_an_unknown_label_is_tab_only(self):
        self.stamp(style={'label': 'evil', 'layout': 'x', 'exFs': '999'}, exhibit='C-12')
        lines, _, _ = self.seen()
        self.assertEqual([l.text for l in lines], ['A1-1'])

    # ---- exhibit number only -----------------------------------------------------------------------------------

    def test_exhibit_only_shows_the_exhibit_and_the_page_number(self):
        self.stamp(style={'label': 'exhibit'}, exhibit='C-12', pages=3, refpage='10-12')
        for pno, expected in enumerate(['C-12-10', 'C-12-11', 'C-12-12']):
            lines, _, size = self.seen(pno)
            self.assertEqual([l.text for l in lines], [expected])
            self.assertEqual(self.corner_of(lines[0].rect, size), 'BR')
            self.assertAlmostEqual(lines[0].size, 16, places=0)

    def test_a_file_without_an_exhibit_number_gets_its_tab_reference(self):
        for exhibit in ('', None):
            with self.subTest(exhibit=exhibit):
                self.stamp(style={'label': 'exhibit'}, exhibit=exhibit)
                lines, _, _ = self.seen()
                self.assertEqual([l.text for l in lines], ['A1-1'])

    def test_later_pages_keep_their_letters_after_the_exhibit(self):
        self.stamp(style={'label': 'exhibit'}, exhibit='C-12', pages=2,
                   extra={'bislater': True, 'prefix': '5', 'suffix': 'A'})
        self.assertEqual([l.text for l in self.seen(0)[0]], ['C-12-5A'])
        self.assertEqual([l.text for l in self.seen(1)[0]], ['C-12-5B'])

    # ---- both ----------------------------------------------------------------------------------------------------

    def test_both_separate_puts_each_reference_in_its_own_corner_and_size(self):
        self.stamp(style={'label': 'both', 'layout': 'separate', 'position': 'BR', 'exPosition': 'TL', 'exFs': '12'},
                   exhibit='C-12')
        lines, _, size = self.seen()
        by_text = {l.text: l for l in lines}
        self.assertEqual(sorted(by_text), ['A1-1', 'C-12'])
        self.assertEqual(self.corner_of(by_text['A1-1'].rect, size), 'BR')
        self.assertEqual(self.corner_of(by_text['C-12'].rect, size), 'TL')
        self.assertAlmostEqual(by_text['C-12'].size, 12, places=0)

    def test_both_separate_can_repeat_the_page_number_with_the_exhibit(self):
        self.stamp(style={'label': 'both', 'layout': 'separate', 'exPosition': 'TR', 'exPage': True}, exhibit='C-12')
        self.assertEqual(sorted(l.text for l in self.seen()[0]), ['A1-1', 'C-12-1'])

    def test_both_separate_never_puts_two_references_in_one_corner(self):
        self.stamp(style={'label': 'both', 'layout': 'separate', 'position': 'BR', 'exPosition': 'BR'}, exhibit='C-12')
        lines, _, size = self.seen()
        corners = sorted(self.corner_of(l.rect, size) for l in lines)
        self.assertEqual(len(set(corners)), 2, lines)

    def test_both_on_one_line(self):
        self.stamp(style={'label': 'both', 'layout': 'single'}, exhibit='C-12')
        self.assertEqual([l.text for l in self.seen()[0]], ['A1 / C-12-1'])

    def test_both_on_two_lines_exhibit_above_tab(self):
        self.stamp(style={'label': 'both', 'layout': 'stack', 'exFs': '12'}, exhibit='C-12')
        lines, _, size = self.seen()
        self.assertEqual([l.text for l in sorted(lines, key=lambda l: l.rect.y0)], ['C-12', 'A1-1'])
        for l in lines:
            self.assertEqual(self.corner_of(l.rect, size), 'BR')

    # ---- long references ---------------------------------------------------------------------------------------

    def test_a_long_reference_is_wrapped_never_shortened(self):
        self.stamp(style={'label': 'exhibit', 'shrink': False}, exhibit=LONG)
        lines, _, size = self.seen()
        self.assertGreater(len(lines), 1)
        self.assertLessEqual(len(lines), 3)
        self.assertEqual(''.join(l.text for l in sorted(lines, key=lambda l: l.rect.y0)), LONG + '-1')
        for l in lines:
            self.assertGreaterEqual(l.rect.x0, 29)
            self.assertLessEqual(l.rect.x1, size[0] - 29)

    def test_a_long_reference_is_made_smaller_when_wrapping_is_off(self):
        self.stamp(style={'label': 'exhibit', 'fs': '30', 'wrap': False, 'shrink': True, 'minFs': '10'},
                   exhibit='CLAIMANT-EXHIBIT-CONSTRUCTION-2025-00458')
        lines, _, size = self.seen()
        self.assertEqual([l.text for l in lines], ['CLAIMANT-EXHIBIT-CONSTRUCTION-2025-00458-1'])
        self.assertLess(lines[0].size, 30)
        self.assertGreaterEqual(lines[0].size, 10)
        self.assertLessEqual(lines[0].rect.x1, size[0] - 29)

    def test_a_reference_that_still_does_not_fit_fails_with_exit_3_and_writes_nothing(self):
        cases = [
            ({'label': 'exhibit', 'wrap': False, 'shrink': False}, LONG),
            ({'label': 'exhibit', 'wrap': True, 'shrink': True, 'minFs': '10'}, 'X' * 120),
            ({'label': 'tab', 'wrap': False, 'shrink': False}, None),
        ]
        for style, exhibit in cases:
            with self.subTest(style=style):
                extra = {'cTab': 'T' * 90} if exhibit is None else None
                res = self.run_stamp(style=style, exhibit=exhibit, extra=extra)
                self.assertEqual(res.returncode, 3, res.stderr + res.stdout)
                self.assertFalse(os.path.exists(self.out))

    def test_a_long_tab_reference_is_wrapped_too(self):
        self.stamp(style={'label': 'tab'}, extra={'cTab': 'TAB-' + '-'.join(['SECTION'] * 12)})
        lines, _, _ = self.seen()
        self.assertGreater(len(lines), 1)

    # ---- rotated pages and the box -----------------------------------------------------------------------------

    def test_rotated_pages_get_upright_references_in_the_corners_the_reader_sees(self):
        for rotation in (90, 180, 270):
            with self.subTest(rotation=rotation):
                self.stamp(style={'label': 'both', 'layout': 'separate', 'position': 'BR', 'exPosition': 'TR'},
                           exhibit='C-12', rotation=rotation)
                lines, _, size = self.seen()
                by_text = {l.text: l for l in lines}
                self.assertEqual(sorted(by_text), ['A1-1', 'C-12'], lines)
                self.assertEqual(self.corner_of(by_text['A1-1'].rect, size), 'BR')
                self.assertEqual(self.corner_of(by_text['C-12'].rect, size), 'TR')
                for l in lines:
                    self.assertEqual(l.dir, (1.0, 0.0), l)
                    self.assertGreaterEqual(l.rect.x0, 0)
                    self.assertLessEqual(l.rect.x1, size[0])
                    self.assertGreaterEqual(l.rect.y0, 0)
                    self.assertLessEqual(l.rect.y1, size[1])

    def test_rotated_pages_show_ink_in_the_corners_the_reader_sees(self):
        """Pixel truth, independent of the text read-back: the rendered (rotated) page has ink in the bottom-right
        and top-right corner bands, and none in the bottom-left one."""
        for rotation in (90, 180, 270):
            with self.subTest(rotation=rotation):
                self.stamp(style={'label': 'both', 'layout': 'separate', 'position': 'BR', 'exPosition': 'TR'},
                           exhibit='C-12', rotation=rotation)
                doc = fitz.open(self.out)
                page = doc[0]
                w, h = page.rect.width, page.rect.height
                pix = page.get_pixmap(matrix=fitz.Matrix(0.5, 0.5))
                doc.close()

                def ink(x0, y0, x1, y1):
                    n, data, stride = pix.n, pix.samples, pix.stride
                    for y in range(int(y0 / 2), int(y1 / 2)):
                        for x in range(int(x0 / 2), int(x1 / 2)):
                            if data[y * stride + x * n] < 128:
                                return True
                    return False

                self.assertTrue(ink(w * 0.75, h - 70, w, h), 'bottom right')
                self.assertTrue(ink(w * 0.75, 0, w, 70), 'top right')
                self.assertFalse(ink(0, h - 70, w * 0.25, h), 'bottom left')

    def test_an_opaque_background_is_drawn_behind_each_reference_a_transparent_one_is_not(self):
        self.stamp(style={'label': 'both', 'layout': 'separate', 'bc': '#ffff00', 'cb': '#ffffff00'}, exhibit='C-12')
        _, drawings, _ = self.seen()
        self.assertEqual(len([d for d in drawings if d.get('fill') is not None]), 2, drawings)
        self.stamp(style={'label': 'both', 'layout': 'separate'}, exhibit='C-12')
        self.assertEqual(self.seen()[1], [])

    def test_the_chosen_font_and_colour_are_used(self):
        self.stamp(style={'label': 'exhibit', 'ft': 'tibo', 'fc': '#ff0000'}, exhibit='C-12')
        doc = fitz.open(self.out)
        self.assertIn('Times-Bold', [f[3] for f in doc[0].get_fonts()])
        spans = [s for b in doc[0].get_text('dict')['blocks'] for l in b.get('lines', []) for s in l['spans']
                 if s['text'].strip() == 'C-12-1']
        doc.close()
        self.assertEqual(spans[0]['color'], 0xff0000)


if __name__ == '__main__':
    unittest.main()
