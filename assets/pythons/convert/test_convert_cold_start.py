"""F5 (upload convert, 2026-12-17): an Office conversion must not hang when LibreOffice starts slowly.

Seen on production 2026-12-17 (an .xlsx upload): convert.py started LibreOffice, slept a fixed 3 seconds and ran
unoconv. LibreOffice was not listening yet (cold start, fresh profile), so unoconv started a LibreOffice of its own,
wrote the PDF, then waited for that LibreOffice to exit, which it never does. The script's 2-minute timeout fired,
the hung unoconv was left running, and attempt 2 converted in 6 seconds: 2 min 10 s for one small file. If every
attempt hangs like this the upload keeps the original file although a PDF was made.

The script must now:
  * wait until LibreOffice answers on its port before running unoconv (no fixed sleep);
  * run unoconv with --no-launch, so unoconv never starts a LibreOffice of its own;
  * kill unoconv when it runs past the timeout;
  * give up on an attempt when LibreOffice exits with an error, or never answers, without running unoconv.

Run:  python -m unittest assets/pythons/convert/test_convert_cold_start.py
Each test runs the real script in a child process with LibreOffice, unoconv, the port check and time.sleep faked,
so nothing is installed, started, killed or slept; every call the script makes is written to a log the test reads.
"""
import json
import os
import subprocess
import sys
import tempfile
import textwrap
import unittest

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'convert.py')

PRELUDE = textwrap.dedent(r'''
    import json, os, runpy, shutil, socket, subprocess, sys, time

    import platform
    platform.system = lambda: 'Linux'
    time.sleep = lambda *_: None

    READY_AFTER = int(os.environ.get('READY_AFTER', '0'))  # failed port checks before LibreOffice answers; -1 = never
    LO_EXIT = os.environ.get('LO_EXIT')                    # LibreOffice exits with this code instead of answering
    UNOCONV = os.environ.get('UNOCONV', 'ok')              # ok | hang
    LOG = os.environ['CALL_LOG']

    state = {'alive': False, 'checks': 0}

    def log(event, **data):
        with open(LOG, 'a') as fh:
            fh.write(json.dumps(dict(event=event, **data)) + '\n')

    def answering():
        return state['alive'] and READY_AFTER >= 0 and state['checks'] >= READY_AFTER

    class FakeSocket:
        def __init__(self, *a, **k): pass
        def __enter__(self): return self
        def __exit__(self, *a): return False
        def settimeout(self, *_): pass
        def close(self): pass
        def connect_ex(self, addr):
            if answering():
                return 0
            if state['alive']:
                state['checks'] += 1
            return 111  # connection refused

    socket.socket = FakeSocket

    class LibreOffice:
        def __init__(self):
            state['alive'] = True
            state['checks'] = 0
            log('libreoffice')
        def poll(self):
            if LO_EXIT is not None:
                state['alive'] = False
                return int(LO_EXIT)
            return None
        def terminate(self): state['alive'] = False
        def kill(self): state['alive'] = False
        def wait(self, timeout=None): return 0

    class Unoconv:
        def __init__(self, args):
            self.args = args
            self.returncode = None
            self.killed = False
            self.no_launch = '--no-launch' in args or '-n' in args
            log('unoconv', answering=answering(), no_launch=self.no_launch)
        def communicate(self, timeout=None):
            if self.killed:
                self.returncode = -9
                return ('', '')
            if UNOCONV == 'hang' or (not answering() and not self.no_launch):
                # Real unoconv with no listener starts its own LibreOffice, converts, then waits forever for it to exit.
                raise subprocess.TimeoutExpired(self.args, timeout)
            if not answering():
                self.returncode = 251  # --no-launch and nothing listening: unoconv gives up
                return ('', 'Error: Unable to connect or start own listener. Aborting.')
            out = self.args[self.args.index('-o') + 1]
            with open(out, 'wb') as fh:
                fh.write(b'%PDF-1.4\n%fake\n%%EOF\n')
            self.returncode = 0
            return ('', '')
        def kill(self):
            self.killed = True
            log('unoconv-killed')
        def terminate(self): self.kill()
        def wait(self, timeout=None): return self.returncode
        def poll(self): return self.returncode

    def fake_popen(args, *a, **k):
        tool = os.path.basename(str(args[0]))
        if tool in ('libreoffice', 'soffice'):
            return LibreOffice()
        if tool == 'unoconv':
            return Unoconv(args)
        raise AssertionError('unexpected Popen ' + repr(args))

    def fake_run(args, *a, **k):
        if isinstance(args, str) and args.startswith('pkill'):
            state['alive'] = False
        if isinstance(args, list) and args[:2] == ['rm', '-rf']:
            shutil.rmtree(args[2], ignore_errors=True)
        return subprocess.CompletedProcess(args, 0)

    subprocess.Popen = fake_popen
    subprocess.run = fake_run

    sys.argv = [os.environ['SCRIPT']] + sys.argv[1:]
    runpy.run_path(os.environ['SCRIPT'], run_name='__main__')
''')

OFFICE = ('a.xlsx', 'b.docx', 'c.pptx')


class ConvertColdStart(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name

    def tearDown(self):
        self.tmp.cleanup()

    def run_convert(self, name, **fake):
        src = os.path.join(self.dir, name)
        with open(src, 'wb') as fh:
            fh.write(b'not really an office file')
        out = os.path.join(self.dir, name + '.pdf')
        log = os.path.join(self.dir, name + '.calls')
        env = dict(os.environ, ROOT_PATH=self.dir + os.sep, SCRIPT=SCRIPT, CALL_LOG=log,
                   **{k: str(v) for k, v in fake.items()})
        proc = subprocess.run([sys.executable, '-c', PRELUDE, src, out, '2002', 'f5-test'],
                              env=env, capture_output=True, text=True, timeout=120)
        calls = []
        if os.path.exists(log):
            with open(log) as fh:
                calls = [json.loads(line) for line in fh]
        return proc, out, calls

    @staticmethod
    def of(calls, event):
        return [c for c in calls if c['event'] == event]

    def assert_converted(self, proc, out):
        self.assertEqual(proc.returncode, 0, f'{proc.stdout}\n{proc.stderr}')
        self.assertTrue(os.path.exists(out) and os.path.getsize(out) > 0, 'no PDF written')

    def assert_failed(self, proc, out):
        self.assertNotEqual(proc.returncode, 0, f'exit 0 although no PDF was made\n{proc.stdout}\n{proc.stderr}')
        self.assertFalse(os.path.exists(out) and os.path.getsize(out) > 0, 'a PDF was written')

    def test_slow_libreoffice_is_waited_for_then_converted_once(self):
        for name in OFFICE:
            with self.subTest(name=name):
                proc, out, calls = self.run_convert(name, READY_AFTER=10)
                self.assert_converted(proc, out)
                unoconv = self.of(calls, 'unoconv')
                self.assertEqual(len(unoconv), 1, calls)
                self.assertTrue(unoconv[0]['answering'], 'unoconv ran before LibreOffice answered')
                self.assertEqual(len(self.of(calls, 'libreoffice')), 1, calls)

    def test_unoconv_never_starts_a_libreoffice_of_its_own(self):
        for name in OFFICE:
            with self.subTest(name=name):
                proc, out, calls = self.run_convert(name, READY_AFTER=0)
                self.assert_converted(proc, out)
                self.assertTrue(all(c['no_launch'] for c in self.of(calls, 'unoconv')), calls)

    def test_hung_unoconv_is_killed_and_the_file_fails(self):
        proc, out, calls = self.run_convert('a.xlsx', READY_AFTER=0, UNOCONV='hang')
        self.assert_failed(proc, out)
        unoconv = self.of(calls, 'unoconv')
        self.assertGreaterEqual(len(unoconv), 1, calls)
        self.assertEqual(len(self.of(calls, 'unoconv-killed')), len(unoconv), 'a hung unoconv was left running')

    def test_libreoffice_that_never_answers_fails_without_running_unoconv(self):
        proc, out, calls = self.run_convert('a.xlsx', READY_AFTER=-1)
        self.assert_failed(proc, out)
        self.assertEqual(self.of(calls, 'unoconv'), [], calls)
        self.assertGreaterEqual(len(self.of(calls, 'libreoffice')), 1, calls)

    def test_libreoffice_that_exits_with_an_error_fails_without_running_unoconv(self):
        proc, out, calls = self.run_convert('a.xlsx', READY_AFTER=5, LO_EXIT=1)
        self.assert_failed(proc, out)
        self.assertEqual(self.of(calls, 'unoconv'), [], calls)


if __name__ == '__main__':
    unittest.main()
