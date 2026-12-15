#!/usr/bin/env python3
"""Auto hyperlink worker for eTabella 3.0 (phase B).

A long-running process speaking JSON lines: it reads one request per line on
stdin and writes exactly one JSON line per request on stdout. Logs go to
stderr only; secrets and the environment are never printed.

Requests
  {"op":"refs","run":R,"refs":[{"id","tab","exhibit"}...],"allowSelf":bool?,"rotateLike20":bool?}
      -> {"op":"refs","run":R,"ok":true,"nRefs":N,"skipped":S,"ambiguous":[{"ref","ids"}]}
  {"op":"file","run":R,"id":ID,"key":OBJECT_KEY,"bucket":?,"endpoint":?}
  {"op":"file","run":R,"id":ID,"path":LOCAL_FILE}            (tests / local use)
      -> {"op":"file","run":R,"id":ID,"ok":true,"pages":N,"noText":bool,
          "links":[...],"counts":{...},"shared":[ref],"ms":int}
      or {"op":"file","run":R,"id":ID,"ok":false,"error":"<short reason>"}
  {"op":"end","run":R}   -> drops the run's index and temp dir
  {"op":"quit"}          -> replies, then exits 0 (EOF on stdin does the same)

Storage credentials come ONLY from the environment (DO_SPACES_KEY,
DO_SPACES_SECRET). Endpoint and bucket come from the message, else from
DO_SPACES_ENDPOINT / DO_SPACES_BUCKET (DO_SPACES_BUCKET_NAME, the name the Node
config uses, is accepted too). boto3 is imported only when a key is downloaded.
A downloaded file is deleted as soon as it has been matched; a local "path" is
never deleted. One bad file never stops the worker.
"""
import io
import json
import os
import shutil
import sys
import tempfile
import time
import uuid

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

import autolink_match as am  # noqa: E402

DEFAULT_REGION = "sgp1"  # as 2.0 (hyperlinking.py / searchDeep.py)


def _log(msg):
    try:
        sys.stderr.write("[autolink] %s\n" % msg)
        sys.stderr.flush()
    except Exception:
        pass


def _default_s3_factory(endpoint, key_id, secret, region, path_style=False):
    import boto3  # lazily: not needed for local paths
    from botocore.client import Config

    s3_opts = {"addressing_style": "path"} if path_style else {}
    return boto3.client(
        "s3",
        region_name=region,
        endpoint_url=endpoint,
        aws_access_key_id=key_id,
        aws_secret_access_key=secret,
        config=Config(
            signature_version="s3v4",
            retries={"max_attempts": 3, "mode": "standard"},
            connect_timeout=15,
            read_timeout=120,
            s3=s3_opts,
        ),
    )


def _error_name(exc):
    """Short, secret-free reason: the error code for storage errors, else the
    exception class name. Never the exception message (it may echo inputs)."""
    resp = getattr(exc, "response", None)
    if isinstance(resp, dict):
        code = (resp.get("Error") or {}).get("Code")
        if code:
            return str(code)[:40]
    return type(exc).__name__[:40]


def _flag(value, default):
    if value is None:
        return default
    return bool(value)


class Worker(object):
    def __init__(self, env=None, s3_factory=None):
        self.env = os.environ if env is None else env
        self._s3_factory = s3_factory or _default_s3_factory
        self._clients = {}
        self.runs = {}

    # -- runs ---------------------------------------------------------------
    def _drop_run(self, run_id):
        run = self.runs.pop(run_id, None)
        if run and run.get("tmp"):
            shutil.rmtree(run["tmp"], ignore_errors=True)
        return run is not None

    def _run_tmp(self, run):
        if not run.get("tmp") or not os.path.isdir(run["tmp"]):
            run["tmp"] = tempfile.mkdtemp(prefix="autolink-")
        return run["tmp"]

    def close(self):
        for run_id in list(self.runs):
            self._drop_run(run_id)

    # -- dispatch -------------------------------------------------------------
    def handle(self, msg):
        if not isinstance(msg, dict):
            return {"ok": False, "error": "request must be a JSON object"}
        op = msg.get("op")
        if op == "refs":
            return self._op_refs(msg)
        if op == "file":
            return self._op_file(msg)
        if op == "end":
            return self._op_end(msg)
        if op == "quit":
            return {"op": "quit", "ok": True}
        return {"op": op if isinstance(op, str) else None, "ok": False, "error": "unknown op"}

    def _op_refs(self, msg):
        run_id = msg.get("run")
        reply = {"op": "refs", "run": run_id}
        if not isinstance(run_id, str) or not run_id:
            reply.update(ok=False, error="missing run")
            return reply
        refs = msg.get("refs")
        if not isinstance(refs, list):
            reply.update(ok=False, error="refs must be a list")
            return reply
        kinds = msg.get("kinds", "TE")
        if kinds not in ("T", "E", "TE"):
            reply.update(ok=False, error="kinds must be T, E or TE")
            return reply
        self._drop_run(run_id)
        index = am.RefIndex(refs, kinds=kinds)
        self.runs[run_id] = {
            "index": index,
            "allowSelf": _flag(msg.get("allowSelf"), True),
            "rotateLike20": _flag(msg.get("rotateLike20"), False),
            "tmp": None,
        }
        reply.update(ok=True, kinds=kinds, nRefs=index.n_refs, skipped=index.skipped, ambiguous=index.ambiguous)
        return reply

    def _op_end(self, msg):
        run_id = msg.get("run")
        self._drop_run(run_id)
        return {"op": "end", "run": run_id, "ok": True}

    def _op_file(self, msg):
        run_id = msg.get("run")
        doc_id = msg.get("id")
        reply = {"op": "file", "run": run_id, "id": doc_id}
        run = self.runs.get(run_id) if isinstance(run_id, str) else None
        if run is None:
            reply.update(ok=False, error="unknown run (send refs first)")
            return reply
        if doc_id is None or doc_id == "":
            reply.update(ok=False, error="missing id")
            return reply
        path = msg.get("path")
        key = msg.get("key")
        if not path and not key:
            reply.update(ok=False, error="missing key or path")
            return reply
        t0 = time.time()
        downloaded = None
        try:
            if path:
                if not isinstance(path, str) or not os.path.isfile(path):
                    reply.update(ok=False, error="file not found")
                    return reply
                pdf_path = path
            else:
                downloaded = os.path.join(self._run_tmp(run), uuid.uuid4().hex + ".pdf")
                err = self._download(msg, str(key), downloaded)
                if err:
                    reply.update(ok=False, error=err)
                    return reply
                pdf_path = downloaded
            try:
                res = am.match_pdf(
                    pdf_path,
                    run["index"],
                    file_id=str(doc_id),
                    allow_self=_flag(msg.get("allowSelf"), run["allowSelf"]),
                    rotate_like_20=_flag(msg.get("rotateLike20"), run["rotateLike20"]),
                )
            except Exception as exc:
                reply.update(ok=False, error="cannot read PDF: %s" % _error_name(exc))
                return reply
            reply.update(ok=True, pages=res["pages"], noText=res["noText"], links=res["links"],
                         counts=res["counts"], shared=res["shared"], ms=int((time.time() - t0) * 1000))
            _log("file %s: %d pages, %d links, %d ms" % (doc_id, res["pages"], res["counts"]["links"], reply["ms"]))
            return reply
        finally:
            if downloaded and os.path.exists(downloaded):
                try:
                    os.remove(downloaded)
                except OSError:
                    _log("could not delete a temp file")

    def _download(self, msg, key, dest):
        key_id = self.env.get("DO_SPACES_KEY")
        secret = self.env.get("DO_SPACES_SECRET")
        if not key_id or not secret:
            return "missing storage credentials"
        endpoint = msg.get("endpoint") or self.env.get("DO_SPACES_ENDPOINT")
        bucket = msg.get("bucket") or self.env.get("DO_SPACES_BUCKET") or self.env.get("DO_SPACES_BUCKET_NAME")
        if not endpoint:
            return "missing storage endpoint"
        if not bucket:
            return "missing storage bucket"
        region = self.env.get("DO_SPACES_REGION") or DEFAULT_REGION
        # MinIO (DO_S3=MINIO, as the Node services' forcePathStyle) needs path-style addresses.
        path_style = str(self.env.get("DO_S3") or "").upper() == "MINIO"
        try:
            cache_key = (endpoint, region, key_id, path_style)
            client = self._clients.get(cache_key)
            if client is None:
                client = self._s3_factory(endpoint, key_id, secret, region, path_style=path_style)
                self._clients[cache_key] = client
            with open(dest, "wb") as f:
                client.download_fileobj(bucket, key, f)
        except Exception as exc:
            return "download failed: %s" % _error_name(exc)
        return None


def _protocol_out():
    """Keep the real stdout for protocol lines only; anything else that writes
    to fd 1 (a library print, a MuPDF message) goes to stderr."""
    try:
        sys.stdout.flush()
        fd = os.dup(1)
        os.dup2(2, 1)
        sys.stdout = sys.stderr
        return io.open(fd, "w", encoding="utf-8", newline="\n")
    except Exception:
        return sys.stdout


def main():
    out = _protocol_out()
    stdin = io.TextIOWrapper(sys.stdin.buffer, encoding="utf-8", errors="replace")
    worker = Worker()

    def send(obj):
        out.write(json.dumps(obj, ensure_ascii=True, separators=(",", ":")) + "\n")
        out.flush()

    try:
        while True:
            line = stdin.readline()
            if not line:
                break  # EOF
            line = line.strip()
            if not line:
                continue
            try:
                msg = json.loads(line)
            except ValueError:
                send({"ok": False, "error": "bad json"})
                continue
            try:
                reply = worker.handle(msg)
            except Exception as exc:  # never let one request kill the worker
                _log("request failed: %s" % _error_name(exc))
                reply = {"op": msg.get("op") if isinstance(msg, dict) else None, "ok": False,
                         "error": "internal error: %s" % _error_name(exc)}
            send(reply)
            if isinstance(msg, dict) and msg.get("op") == "quit":
                break
    finally:
        worker.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
