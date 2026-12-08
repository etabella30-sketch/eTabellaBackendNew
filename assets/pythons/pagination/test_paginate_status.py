"""P-3 (pagination report 2026-12-07): paginate.py must exit non-zero when it did not write a stamped PDF.

Node (apps/pagination PaginateService.editFile) treats exit code 0 as "stamped"; before this fix every error was
caught, written to stderr and the script still exited 0, so failures were recorded as paginated.

Run:  python -m unittest assets/pythons/pagination/test_paginate_status.py   (needs PyMuPDF)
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
STYLE = {"bc": "#ffffff", "fc": "#000000", "fs": "12", "ft": "arial", "isHide": False, "position": "BR"}


class PaginateExitStatus(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name
        self.env = dict(os.environ, ROOT_PATH=self.dir + os.sep)

    def tearDown(self):
        self.tmp.cleanup()

    def make_pdf(self, name='in.pdf', pages=3):
        path = os.path.join(self.dir, name)
        doc = fitz.open()
        for _ in range(pages):
            doc.new_page(width=595, height=842)
        doc.save(path)
        doc.close()
        return path

    def run_script(self, data):
        return subprocess.run([sys.executable, SCRIPT, json.dumps(data), 'test'],
                              cwd=self.dir, env=self.env, capture_output=True, text=True, timeout=120)

    def job(self, **over):
        data = {"nID": "t1", "cTab": "A1", "cPath": "doc/x/in.pdf", "cRefpage": "5-7", "jPagination": STYLE,
                "input": self.make_pdf(), "output": os.path.join(self.dir, 'out.pdf')}
        data.update(over)
        return data

    def test_success_exits_zero_and_stamps_every_page(self):
        data = self.job()
        res = self.run_script(data)
        self.assertEqual(res.returncode, 0, res.stderr)
        doc = fitz.open(data['output'])
        try:
            self.assertEqual([p.get_text().strip() for p in doc], ['A1-5', 'A1-6', 'A1-7'])
        finally:
            doc.close()

    def test_missing_input_exits_non_zero(self):
        res = self.run_script(self.job(input=os.path.join(self.dir, 'nope.pdf')))
        self.assertNotEqual(res.returncode, 0)
        self.assertFalse(os.path.exists(os.path.join(self.dir, 'out.pdf')))

    def test_corrupt_input_exits_non_zero(self):
        bad = os.path.join(self.dir, 'bad.pdf')
        with open(bad, 'wb') as f:
            f.write(b'this is not a pdf')
        res = self.run_script(self.job(input=bad))
        self.assertNotEqual(res.returncode, 0)

    def test_unwritable_output_exits_non_zero(self):
        res = self.run_script(self.job(output=os.path.join(self.dir, 'no-such-dir', 'out.pdf')))
        self.assertNotEqual(res.returncode, 0)

    def test_missing_page_reference_exits_non_zero(self):
        res = self.run_script(self.job(cRefpage=''))
        self.assertNotEqual(res.returncode, 0)

    def test_missing_tab_exits_non_zero(self):
        res = self.run_script(self.job(cTab=''))
        self.assertNotEqual(res.returncode, 0)


if __name__ == '__main__':
    unittest.main()
