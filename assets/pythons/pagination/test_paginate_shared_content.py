"""Pages that share one content stream get one number each (2026-12-07).

A PDF made with PDFsam (production tab A8, 808 pages) had all 404 even pages pointing at the same content stream.
The stamp was added to that shared stream once per page, so every even page showed all 404 even numbers on top of
each other. Each page must get its own copy of shared content before it is stamped; the page itself must not change.

Run:  python -m unittest assets/pythons/pagination/test_paginate_shared_content.py   (needs PyMuPDF)
Everything is written under a fresh temp folder; nothing touches storage or a database.
"""
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest

import fitz

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'paginate.py')
STYLE = {"bc": "#ffffff00", "fc": "#000000", "cb": "#ffffff00", "fs": "12", "ft": "cobo", "isHide": False, "position": "BR"}


def make_shared_pdf(path, pages=6, shared='array'):
    """Odd pages have their own text; every even page points at the content of page 2 and at one resource dictionary.

    shared='array': `/Contents 818 0 R` where object 818 is an ARRAY of streams, one object for all even pages, as
    PDFsam wrote production tab A8. PyMuPDF appends the stamp's stream to that array, so all even pages got it.
    shared='stream': `/Contents 818 0 R` where 818 is a single stream (PyMuPDF already copes with this one).
    """
    doc = fitz.open()
    for i in range(pages):
        page = doc.new_page(width=595, height=842)
        page.insert_text((72, 100), f'body {i + 1}' if i % 2 == 0 else 'shared body')
    second = doc[1]
    streams = second.get_contents()
    resources = doc.get_new_xref()
    kind, value = doc.xref_get_key(second.xref, 'Resources')
    doc.update_object(resources, value if kind == 'dict' else doc.xref_object(int(value.split()[0])))
    if shared == 'array':
        contents = doc.get_new_xref()
        doc.update_object(contents, '[' + ' '.join(f'{x} 0 R' for x in streams) + ']')
    else:
        contents = streams[0]
    for i in range(1, pages, 2):
        doc.xref_set_key(doc[i].xref, 'Contents', f'{contents} 0 R')
        doc.xref_set_key(doc[i].xref, 'Resources', f'{resources} 0 R')
    doc.save(path)
    doc.close()


class PaginateSharedContent(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name
        self.env = dict(os.environ, ROOT_PATH=self.dir + os.sep)
        self.src = os.path.join(self.dir, 'in.pdf')
        self.out = os.path.join(self.dir, 'out.pdf')

    def tearDown(self):
        self.tmp.cleanup()

    def run_stamper(self, pages):
        data = {"nID": "t1", "cTab": "A8", "cPath": "doc/x/in.pdf", "cRefpage": f"1-{pages}", "jPagination": STYLE,
                "input": self.src, "output": self.out}
        res = subprocess.run([sys.executable, SCRIPT, json.dumps(data), 'test'], cwd=self.dir, env=self.env,
                             capture_output=True, text=True, timeout=120)
        self.assertEqual(res.returncode, 0, res.stderr)

    def test_the_test_pdf_really_shares_the_even_pages(self):
        for shared in ('array', 'stream'):
            with self.subTest(shared=shared):
                make_shared_pdf(self.src, shared=shared)
                doc = fitz.open(self.src)
                ref = doc.xref_get_key(doc[1].xref, 'Contents')
                self.assertEqual(ref[0], 'xref')
                self.assertEqual(doc.xref_get_key(doc[3].xref, 'Contents'), ref)
                self.assertEqual(doc.xref_get_key(doc[5].xref, 'Contents'), ref)
                self.assertEqual(doc.xref_is_stream(int(ref[1].split()[0])), shared == 'stream')
                doc.close()

    def test_every_page_shows_only_its_own_number(self):
        for shared in ('array', 'stream'):
            with self.subTest(shared=shared):
                make_shared_pdf(self.src, shared=shared)
                self.run_stamper(6)
                doc = fitz.open(self.out)
                got = [re.findall(r'A8-\d+', page.get_text()) for page in doc]
                doc.close()
                self.assertEqual(got, [[f'A8-{i + 1}'] for i in range(6)])

    def test_the_page_content_itself_is_kept(self):
        make_shared_pdf(self.src)
        self.run_stamper(6)
        doc = fitz.open(self.out)
        for i, page in enumerate(doc):
            with self.subTest(page=i + 1):
                self.assertIn(f'body {i + 1}' if i % 2 == 0 else 'shared body', page.get_text())
        doc.close()

    def test_a_pdf_without_shared_content_is_stamped_as_before(self):
        doc = fitz.open()
        for i in range(3):
            doc.new_page(width=595, height=842).insert_text((72, 100), f'body {i + 1}')
        doc.save(self.src)
        doc.close()
        self.run_stamper(3)
        doc = fitz.open(self.out)
        got = [(re.findall(r'A8-\d+', p.get_text()), f'body {i + 1}' in p.get_text()) for i, p in enumerate(doc)]
        doc.close()
        self.assertEqual(got, [([f'A8-{i + 1}'], True) for i in range(3)])

    def test_a_long_shared_document_in_many_batches(self):
        make_shared_pdf(self.src, pages=45)  # more than four batches of ten, stamped in parallel
        self.run_stamper(45)
        doc = fitz.open(self.out)
        wrong = [(i + 1, re.findall(r'A8-\d+', p.get_text())) for i, p in enumerate(doc)
                 if re.findall(r'A8-\d+', p.get_text()) != [f'A8-{i + 1}']]
        doc.close()
        self.assertEqual(wrong, [])


if __name__ == '__main__':
    unittest.main()
