"""Stamp style (Admin > Case > Documents page numbers, 2026-12-07): a transparent box and a choice of font.

Before: the box colour lost its transparency ('#ffffff00' was drawn white) and the font was always Helvetica.

Run:  python -m unittest assets/pythons/pagination/test_paginate_style.py   (needs PyMuPDF)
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
BASE = {"bc": "#ffffff", "fc": "#000000", "cb": "#ffffff", "fs": "12", "ft": "arial", "isHide": False, "position": "BR"}


class PaginateStyle(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name
        self.env = dict(os.environ, ROOT_PATH=self.dir + os.sep)

    def tearDown(self):
        self.tmp.cleanup()

    def stamp(self, **style):
        src = os.path.join(self.dir, 'in.pdf')
        out = os.path.join(self.dir, 'out.pdf')
        doc = fitz.open()
        doc.new_page(width=595, height=842)
        doc.save(src)
        doc.close()
        data = {"nID": "t1", "cTab": "A1", "cPath": "doc/x/in.pdf", "cRefpage": "1-1", "jPagination": dict(BASE, **style),
                "input": src, "output": out}
        res = subprocess.run([sys.executable, SCRIPT, json.dumps(data), 'test'], cwd=self.dir, env=self.env,
                             capture_output=True, text=True, timeout=120)
        self.assertEqual(res.returncode, 0, res.stderr)
        doc = fitz.open(out)
        page = doc[0]
        result = {
            'text': page.get_text().strip(),
            'drawings': page.get_drawings(),
            'fonts': [f[3] for f in page.get_fonts()],
        }
        doc.close()
        return result

    # ---- box ---------------------------------------------------------------------------------------------------

    def test_an_opaque_box_is_drawn_behind_the_number(self):
        r = self.stamp(bc='#ffffff')
        self.assertEqual(r['text'], 'A1-1')
        self.assertTrue(any(d.get('fill') is not None for d in r['drawings']), r['drawings'])

    def test_a_transparent_box_draws_nothing_only_the_number(self):
        r = self.stamp(bc='#ffffff00', cb='#ffffff00')
        self.assertEqual(r['text'], 'A1-1')
        self.assertEqual(r['drawings'], [])

    def test_the_word_transparent_is_understood_too(self):
        r = self.stamp(bc='transparent', cb='transparent')
        self.assertEqual(r['drawings'], [])

    def test_a_transparent_border_leaves_only_the_fill(self):
        r = self.stamp(bc='#ffff00', cb='#ffffff00')
        fills = [d for d in r['drawings'] if d.get('fill') is not None]
        self.assertTrue(fills)
        self.assertTrue(all(d.get('color') is None for d in fills), fills)

    # ---- font --------------------------------------------------------------------------------------------------

    def test_the_font_chosen_is_used(self):
        cases = {
            'arial': 'Helvetica', 'helv': 'Helvetica', 'hebo': 'Helvetica-Bold',
            'times': 'Times-Roman', 'tiro': 'Times-Roman', 'tibo': 'Times-Bold',
            'cour': 'Courier', 'cobo': 'Courier-Bold',
            'georgia': 'Times-Roman', 'verdana': 'Helvetica',  # 2.0 names map to the nearest built-in font
            'Wingdings': 'Helvetica',  # unknown: the default
        }
        for ft, expected in cases.items():
            with self.subTest(ft=ft):
                r = self.stamp(ft=ft)
                self.assertEqual(r['text'], 'A1-1')
                self.assertIn(expected, r['fonts'])


if __name__ == '__main__':
    unittest.main()
