"""F2 (upload convert, 2026-12-16): convert.py must exit non-zero when it did not write a PDF.

Node (apps/upload ConvertService.convertToPdf) treats exit code 0 as "converted". Before this fix the Linux Office
path (Word, Excel, PowerPoint) caught every failure, returned False and the script still exited 0. Node then found no
PDF, threw, and Bull retried three times, five minutes apart, before the row went silent instead of saying
"could not be converted". A missing input file and an unsupported format also exited 0.

convert.py also imported the e-mail libraries (extract_msg, html2text) at the top. On production html2text was
missing, so EVERY conversion (Office, image, e-mail) died on the import. Those libraries are now loaded only by the
e-mail path.

Run:  python -m unittest assets/pythons/convert/test_convert_status.py   (needs Pillow and reportlab)
Each test runs the real script in a child process. LibreOffice and unoconv are replaced by a fake inside that child,
so nothing is installed, started or killed; everything is written under a fresh temp folder.
"""
import os
import struct
import subprocess
import sys
import tempfile
import textwrap
import unittest
import zlib

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'convert.py')

# Runs in the child before convert.py: Linux code path, a fake LibreOffice/unoconv, and optionally blocked modules.
PRELUDE = textwrap.dedent(r'''
    import os, runpy, shutil, subprocess, sys, time

    for name in filter(None, os.environ.get('BLOCK_MODULES', '').split(',')):
        sys.modules[name] = None  # "import name" now raises ImportError, as if the package were not installed

    import platform
    platform.system = lambda: 'Linux'
    time.sleep = lambda *_: None

    import socket
    class _Socket:  # F5: the script now waits for LibreOffice to answer on its port; the fake one answers at once
        def __init__(self, *a, **k): pass
        def __enter__(self): return self
        def __exit__(self, *a): return False
        def settimeout(self, *_): pass
        def close(self): pass
        def connect_ex(self, addr): return 0
    socket.socket = _Socket

    MODE = os.environ.get('FAKE_UNOCONV', 'ok')

    class _Proc:
        def __init__(self, returncode=0):
            self.returncode = returncode
        def communicate(self, timeout=None):
            return ('', '' if self.returncode == 0 else 'unoconv: conversion failed')
        def terminate(self): pass
        def kill(self): pass
        def wait(self, timeout=None): return self.returncode
        def poll(self): return self.returncode

    def fake_popen(args, *a, **k):
        tool = os.path.basename(str(args[0]))
        if tool in ('libreoffice', 'soffice'):
            if MODE == 'missing':
                raise FileNotFoundError(2, 'No such file or directory', tool)
            return _Proc(0)
        if tool == 'unoconv':
            if MODE == 'fail':
                return _Proc(1)
            if MODE == 'ok':
                out = args[args.index('-o') + 1]
                with open(out, 'wb') as fh:
                    fh.write(b'%PDF-1.4\n%fake\n%%EOF\n')
            return _Proc(0)  # 'ok-no-output': says it worked, writes nothing
        raise AssertionError('unexpected Popen ' + repr(args))

    def fake_run(args, *a, **k):
        if isinstance(args, list) and args[:2] == ['rm', '-rf']:
            shutil.rmtree(args[2], ignore_errors=True)
        return subprocess.CompletedProcess(args, 0)

    subprocess.Popen = fake_popen
    subprocess.run = fake_run

    sys.argv = [os.environ['SCRIPT']] + sys.argv[1:]
    runpy.run_path(os.environ['SCRIPT'], run_name='__main__')
''')

def _png(width=4, height=3, rgb=(200, 30, 30)):
    """A small solid PNG built by hand, so the test does not need Pillow itself."""
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data) & 0xffffffff)
    raw = b''.join(b'\x00' + bytes(rgb) * width for _ in range(height))
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 2, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(raw)) + chunk(b'IEND', b''))


PNG = _png()


class ConvertExitStatus(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name

    def tearDown(self):
        self.tmp.cleanup()

    def file(self, name, data=b'not really an office file'):
        path = os.path.join(self.dir, name)
        with open(path, 'wb') as fh:
            fh.write(data)
        return path

    def run_convert(self, src, fake='ok', block=()):
        out = os.path.join(self.dir, 'out.pdf')
        env = dict(os.environ, ROOT_PATH=self.dir + os.sep, SCRIPT=SCRIPT, FAKE_UNOCONV=fake,
                   BLOCK_MODULES=','.join(block))
        proc = subprocess.run([sys.executable, '-c', PRELUDE, src, out, '2002', 'f2-test'],
                              env=env, capture_output=True, text=True, timeout=120)
        return proc, out

    def assert_failed(self, proc, out):
        self.assertNotEqual(proc.returncode, 0, f'exit 0 although no PDF was made\n{proc.stdout}\n{proc.stderr}')
        self.assertFalse(os.path.exists(out) and os.path.getsize(out) > 0, 'a PDF was written')

    def assert_converted(self, proc, out):
        self.assertEqual(proc.returncode, 0, f'{proc.stdout}\n{proc.stderr}')
        self.assertTrue(os.path.exists(out) and os.path.getsize(out) > 0, 'no PDF written')

    # ---- Office files (Linux: LibreOffice + unoconv) ------------------------------------------------------------

    def test_office_converted_exits_zero(self):
        for name in ('a.xlsx', 'b.docx', 'c.pptx'):
            with self.subTest(name=name):
                self.assert_converted(*self.run_convert(self.file(name), fake='ok'))

    def test_office_when_libreoffice_is_not_installed_exits_non_zero(self):
        self.assert_failed(*self.run_convert(self.file('a.xlsx'), fake='missing'))

    def test_office_when_unoconv_fails_exits_non_zero(self):
        for name in ('a.xlsx', 'b.docx', 'c.pptx'):
            with self.subTest(name=name):
                self.assert_failed(*self.run_convert(self.file(name), fake='fail'))

    def test_office_when_unoconv_says_ok_but_writes_nothing_exits_non_zero(self):
        self.assert_failed(*self.run_convert(self.file('a.xlsx'), fake='ok-no-output'))

    # ---- input the script cannot handle -------------------------------------------------------------------------

    def test_missing_input_file_exits_non_zero(self):
        self.assert_failed(*self.run_convert(os.path.join(self.dir, 'gone.xlsx')))

    def test_unsupported_format_exits_non_zero(self):
        self.assert_failed(*self.run_convert(self.file('a.xyz')))

    # ---- images ------------------------------------------------------------------------------------------------

    def test_image_converted_exits_zero(self):
        self.assert_converted(*self.run_convert(self.file('red.png', PNG)))

    def test_broken_image_exits_non_zero(self):
        self.assert_failed(*self.run_convert(self.file('broken.png', b'not a png')))

    # ---- the e-mail libraries are needed by e-mail files only -----------------------------------------------------

    def test_office_converts_without_the_email_libraries(self):
        self.assert_converted(*self.run_convert(self.file('a.xlsx'), fake='ok', block=('html2text', 'extract_msg')))

    def test_image_converts_without_the_email_libraries(self):
        self.assert_converted(*self.run_convert(self.file('red.png', PNG), block=('html2text', 'extract_msg')))

    def test_email_without_html2text_exits_non_zero(self):
        self.assert_failed(*self.run_convert(self.file('m.msg'), block=('html2text',)))


if __name__ == '__main__':
    unittest.main()
