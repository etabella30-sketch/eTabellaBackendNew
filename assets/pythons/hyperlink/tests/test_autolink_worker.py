"""Tests for autolink_worker (JSON-lines worker for eTabella 3.0 Auto hyperlink).

No network: the storage client is replaced by a fake in the in-process tests;
the subprocess test only uses local files ("path").
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)

import autolink_worker as aw  # noqa: E402

try:
    import fitz
    HAS_FITZ = True
except ImportError:  # pragma: no cover
    HAS_FITZ = False

SECRET = "s3cr3t-Value-For-Test-0001"
KEY_ID = "KEYID-For-Test-0001"

REFS = [
    {"id": "d1", "tab": "A3", "exhibit": None},
    {"id": "d2", "tab": None, "exhibit": "C-12"},
    {"id": "d3", "tab": None, "exhibit": "R-5"},
    {"id": "d4", "tab": None, "exhibit": "r 5"},
]


def make_pdf(path, lines):
    doc = fitz.open()
    page = doc.new_page()
    y = 100
    for text in lines:
        page.insert_text((72, y), text, fontsize=11)
        y += 16
    doc.save(path)
    doc.close()


class FakeClient(object):
    def __init__(self, pdf_bytes=None, error=None):
        self.pdf_bytes = pdf_bytes
        self.error = error
        self.calls = []
        self.dest_names = []

    def download_fileobj(self, bucket, key, fileobj):
        self.calls.append((bucket, key))
        self.dest_names.append(getattr(fileobj, "name", None))
        if self.error is not None:
            raise self.error
        fileobj.write(self.pdf_bytes)


class FakeFactory(object):
    def __init__(self, client):
        self.client = client
        self.args = []
        self.path_style = []

    def __call__(self, endpoint, key_id, secret, region, path_style=False):
        self.args.append((endpoint, key_id, secret, region))
        self.path_style.append(path_style)
        return self.client


@unittest.skipUnless(HAS_FITZ, "PyMuPDF (fitz) not installed")
class WorkerInProcessTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="autolink-wtest-")
        self.pdf = os.path.join(self.tmp, "doc.pdf")
        make_pdf(self.pdf, ["See {A3} and Exhibit C-12, p. 4.", "Also R-5 twice."])
        with open(self.pdf, "rb") as f:
            self.pdf_bytes = f.read()
        self.env = {
            "DO_SPACES_KEY": KEY_ID,
            "DO_SPACES_SECRET": SECRET,
            "DO_SPACES_ENDPOINT": "https://example.invalid",
            "DO_SPACES_BUCKET": "bucket-env",
        }
        self.client = FakeClient(pdf_bytes=self.pdf_bytes)
        self.factory = FakeFactory(self.client)
        self.w = aw.Worker(env=self.env, s3_factory=self.factory)

    def tearDown(self):
        self.w.close()
        shutil.rmtree(self.tmp, ignore_errors=True)

    def refs(self, run="r1", **extra):
        msg = {"op": "refs", "run": run, "refs": REFS}
        msg.update(extra)
        return self.w.handle(msg)

    def test_refs_kinds_choose_tab_or_exhibit_and_refuse_others(self):
        both = self.refs()
        tabs = self.refs(run="r2", kinds="T")
        exhibits = self.refs(run="r3", kinds="E")
        self.assertEqual((both["kinds"], tabs["kinds"], exhibits["kinds"]), ("TE", "T", "E"))
        self.assertTrue(tabs["ok"] and exhibits["ok"])
        self.assertLess(tabs["nRefs"], both["nRefs"])
        self.assertLess(exhibits["nRefs"], both["nRefs"])
        bad = self.refs(run="r4", kinds="X")
        self.assertFalse(bad["ok"])
        self.assertEqual(bad["error"], "kinds must be T, E or TE")

    def test_refs_builds_index_and_reports_ambiguous(self):
        rep = self.refs()
        self.assertEqual(rep["op"], "refs")
        self.assertEqual(rep["run"], "r1")
        self.assertTrue(rep["ok"])
        self.assertEqual(rep["nRefs"], 3)
        self.assertEqual(rep["ambiguous"], [{"ref": "R-5", "ids": ["d3", "d4"]}])

    def test_file_with_local_path(self):
        self.refs()
        rep = self.w.handle({"op": "file", "run": "r1", "id": "d9", "path": self.pdf})
        self.assertTrue(rep["ok"], rep)
        self.assertEqual((rep["op"], rep["run"], rep["id"]), ("file", "r1", "d9"))
        self.assertEqual(rep["pages"], 1)
        self.assertFalse(rep["noText"])
        self.assertEqual([l["target"] for l in rep["links"]], ["d1", "d2"])
        self.assertEqual(rep["links"][1]["toPage"], 4)
        self.assertEqual(rep["counts"]["links"], 2)
        self.assertEqual(rep["counts"]["ambiguous"], 1)
        self.assertEqual(rep["shared"], ["R-5"])
        self.assertTrue(os.path.exists(self.pdf), "a caller's local file must never be deleted")
        self.assertEqual(self.factory.args, [], "no storage client for a local path")

    def test_allow_self_from_refs_and_per_file_override(self):
        self.refs(allowSelf=False)
        rep = self.w.handle({"op": "file", "run": "r1", "id": "d2", "path": self.pdf})
        self.assertEqual([l["target"] for l in rep["links"]], ["d1"])
        self.assertEqual(rep["counts"]["selfSkipped"], 1)
        rep = self.w.handle({"op": "file", "run": "r1", "id": "d2", "path": self.pdf, "allowSelf": True})
        self.assertEqual([l["target"] for l in rep["links"]], ["d1", "d2"])

    def test_unknown_run(self):
        rep = self.w.handle({"op": "file", "run": "nope", "id": "d1", "path": self.pdf})
        self.assertFalse(rep["ok"])
        self.assertIn("run", rep["error"])

    def test_bad_files_do_not_stop_the_worker(self):
        self.refs()
        rep = self.w.handle({"op": "file", "run": "r1", "id": "x", "path": os.path.join(self.tmp, "missing.pdf")})
        self.assertFalse(rep["ok"])
        self.assertEqual(rep["id"], "x")
        bad = os.path.join(self.tmp, "bad.pdf")
        with open(bad, "wb") as f:
            f.write(b"this is not a pdf at all")
        rep = self.w.handle({"op": "file", "run": "r1", "id": "y", "path": bad})
        self.assertFalse(rep["ok"])
        rep = self.w.handle({"op": "file", "run": "r1", "id": "z", "path": self.pdf})
        self.assertTrue(rep["ok"])

    def test_missing_fields(self):
        self.refs()
        self.assertFalse(self.w.handle({"op": "file", "run": "r1", "path": self.pdf})["ok"])
        self.assertFalse(self.w.handle({"op": "file", "run": "r1", "id": "d1"})["ok"])
        self.assertFalse(self.w.handle({"op": "refs", "run": "r2", "refs": "notalist"})["ok"])
        self.assertFalse(self.w.handle({"op": "refs", "refs": []})["ok"])

    def test_unknown_op(self):
        rep = self.w.handle({"op": "dance"})
        self.assertFalse(rep["ok"])

    def test_key_downloads_with_env_credentials_and_deletes_temp_file(self):
        self.refs()
        rep = self.w.handle({"op": "file", "run": "r1", "id": "d9", "key": "case/abc.pdf",
                             "secret": "ignored-message-secret"})
        self.assertTrue(rep["ok"], rep)
        self.assertEqual([l["target"] for l in rep["links"]], ["d1", "d2"])
        self.assertEqual(self.client.calls, [("bucket-env", "case/abc.pdf")])
        endpoint, key_id, secret, region = self.factory.args[0]
        self.assertEqual((endpoint, key_id, secret), ("https://example.invalid", KEY_ID, SECRET))
        self.assertTrue(region)
        dest = self.client.dest_names[0]
        self.assertTrue(dest)
        self.assertFalse(os.path.exists(dest), "downloaded temp file must be deleted")
        self.assertNotIn("abc", os.path.basename(dest), "temp name must not come from the key")

    def test_minio_storage_uses_path_style_addressing(self):
        # As the Node services do for DO_S3=MINIO (forcePathStyle); DigitalOcean Spaces keeps the default.
        self.refs()
        self.assertTrue(self.w.handle({"op": "file", "run": "r1", "id": "d9", "key": "a.pdf"})["ok"])
        self.assertEqual(self.factory.path_style, [False])
        env = dict(self.env, DO_S3="MINIO")
        factory = FakeFactory(FakeClient(pdf_bytes=self.pdf_bytes))
        w = aw.Worker(env=env, s3_factory=factory)
        try:
            w.handle({"op": "refs", "run": "r1", "refs": REFS})
            self.assertTrue(w.handle({"op": "file", "run": "r1", "id": "d9", "key": "a.pdf"})["ok"])
            self.assertEqual(factory.path_style, [True])
        finally:
            w.close()

    def test_bucket_and_endpoint_from_message(self):
        self.refs()
        rep = self.w.handle({"op": "file", "run": "r1", "id": "d9", "key": "k.pdf",
                             "bucket": "bucket-msg", "endpoint": "https://msg.invalid"})
        self.assertTrue(rep["ok"], rep)
        self.assertEqual(self.client.calls, [("bucket-msg", "k.pdf")])
        self.assertEqual(self.factory.args[0][0], "https://msg.invalid")

    def test_missing_credentials_fails_without_client(self):
        w = aw.Worker(env={"DO_SPACES_ENDPOINT": "https://e.invalid", "DO_SPACES_BUCKET": "b"},
                      s3_factory=self.factory)
        try:
            w.handle({"op": "refs", "run": "r1", "refs": REFS})
            rep = w.handle({"op": "file", "run": "r1", "id": "d9", "key": "k.pdf"})
            self.assertFalse(rep["ok"])
            self.assertIn("credential", rep["error"])
            self.assertEqual(self.factory.args, [])
        finally:
            w.close()

    def test_download_error_is_short_and_has_no_secret(self):
        self.client.error = RuntimeError("boom with %s and %s inside" % (SECRET, KEY_ID))
        self.refs()
        rep = self.w.handle({"op": "file", "run": "r1", "id": "d9", "key": "k.pdf"})
        self.assertFalse(rep["ok"])
        dumped = json.dumps(rep)
        self.assertNotIn(SECRET, dumped)
        self.assertNotIn(KEY_ID, dumped)
        self.assertLessEqual(len(rep["error"]), 120)
        dest = self.client.dest_names[0]
        self.assertFalse(dest and os.path.exists(dest), "partial download must be deleted")

    def test_end_drops_run_and_temp_dir(self):
        self.refs()
        self.w.handle({"op": "file", "run": "r1", "id": "d9", "key": "k.pdf"})
        run_dir = os.path.dirname(self.client.dest_names[0])
        self.assertTrue(os.path.isdir(run_dir))
        rep = self.w.handle({"op": "end", "run": "r1"})
        self.assertTrue(rep["ok"])
        self.assertFalse(os.path.exists(run_dir))
        rep = self.w.handle({"op": "file", "run": "r1", "id": "d9", "path": self.pdf})
        self.assertFalse(rep["ok"])

    def test_refs_again_replaces_the_run_index(self):
        self.refs()
        rep = self.w.handle({"op": "refs", "run": "r1", "refs": [{"id": "z", "tab": "A3"}]})
        self.assertEqual(rep["nRefs"], 1)
        rep = self.w.handle({"op": "file", "run": "r1", "id": "d9", "path": self.pdf})
        self.assertEqual([l["target"] for l in rep["links"]], ["z"])


@unittest.skipUnless(HAS_FITZ, "PyMuPDF (fitz) not installed")
class WorkerProcessTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="autolink-wproc-")
        self.pdf = os.path.join(self.tmp, "doc.pdf")
        make_pdf(self.pdf, ["See {A3} and Exhibit C-12."])

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def run_worker(self, lines, close_without_quit=False):
        env = dict(os.environ)
        env["PYTHONIOENCODING"] = "utf-8"
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        p = subprocess.Popen(
            [sys.executable, os.path.join(ROOT, "autolink_worker.py")],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, cwd=self.tmp,
        )
        data = "".join(l + "\n" for l in lines).encode("utf-8")
        out, err = p.communicate(input=data, timeout=120)
        return p.returncode, out.decode("utf-8"), err.decode("utf-8", "replace")

    def test_protocol_one_json_line_per_request(self):
        requests = [
            json.dumps({"op": "refs", "run": "R", "refs": REFS}),
            json.dumps({"op": "file", "run": "R", "id": "d9", "path": self.pdf}),
            "this is not json",
            json.dumps({"op": "file", "run": "R", "id": "x", "path": os.path.join(self.tmp, "nope.pdf")}),
            json.dumps({"op": "file", "run": "R", "id": "d9", "path": self.pdf}),
            json.dumps({"op": "what"}),
            json.dumps({"op": "end", "run": "R"}),
            json.dumps({"op": "quit"}),
            json.dumps({"op": "refs", "run": "after-quit", "refs": []}),
        ]
        code, out, err = self.run_worker(requests)
        self.assertEqual(code, 0, err)
        lines = out.splitlines()
        self.assertEqual(len(lines), 8, out)
        replies = [json.loads(l) for l in lines]
        self.assertEqual([r.get("ok") for r in replies], [True, True, False, False, True, False, True, True])
        self.assertEqual(replies[0]["nRefs"], 3)
        self.assertEqual([l["target"] for l in replies[1]["links"]], ["d1", "d2"])
        self.assertEqual(replies[7]["op"], "quit")

    def test_eof_exits_cleanly(self):
        code, out, err = self.run_worker([json.dumps({"op": "refs", "run": "R", "refs": REFS})])
        self.assertEqual(code, 0, err)
        self.assertEqual(len(out.splitlines()), 1)


if __name__ == "__main__":
    unittest.main()
