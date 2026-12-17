"""Database access for the OCR worker: only the et_ocr3_* procedures of migration 2026-12-16d.

Every call is `SELECT public.et_<name>(%s::json, %s)` with the values as a JSON parameter (never SQL text built from
values) and a fixed list of names. One connection per OcrDb: the heartbeat thread gets its own OcrDb.
"""
import json
import os

ALLOWED = frozenset({'ocr3_claim', 'ocr3_progress', 'ocr3_heartbeat', 'ocr3_finish'})
CURSOR = 'ocr3c'


class OcrDb:
    def __init__(self, connect, reconnect_errors=()):
        """connect: a callable that opens a DB-API connection. reconnect_errors: errors that mean the connection was
        lost (the call is tried once more on a new connection)."""
        self._connect = connect
        self._reconnect_errors = tuple(reconnect_errors)
        self._conn = None

    def call(self, name, params):
        if name not in ALLOWED:
            raise ValueError(f'not an OCR procedure: {name!r}')
        payload = json.dumps(params or {}, default=str)
        for attempt in (1, 2):
            if self._conn is None:
                self._conn = self._connect()
            conn = self._conn
            try:
                with conn.cursor() as cur:
                    cur.execute(f'SELECT public.et_{name}(%s::json, %s)', (payload, CURSOR))
                    cur.execute(f'FETCH ALL IN "{CURSOR}"')
                    cols = [d[0] for d in cur.description or []]
                    rows = [dict(zip(cols, row)) for row in cur.fetchall()]
                conn.commit()
                return rows
            except self._reconnect_errors:
                self.close()
                if attempt == 2:
                    raise
            except Exception:
                try:
                    conn.rollback()
                except Exception:
                    self.close()
                raise
        return []

    def one(self, name, params):
        rows = self.call(name, params)
        return rows[0] if rows else {}

    def close(self):
        if self._conn is not None:
            try:
                self._conn.close()
            except Exception:
                pass
        self._conn = None


def db_from_env(env=None):
    """OCR_DB_DSN (libpq string), else the usual PGHOST / PGPORT / PGDATABASE / PGUSER / PGPASSWORD variables."""
    import psycopg2
    env = os.environ if env is None else env
    dsn = env.get('OCR_DB_DSN', '')

    def connect():
        conn = psycopg2.connect(dsn, application_name='etabella-ocr-worker', connect_timeout=10)
        conn.autocommit = False
        return conn
    return OcrDb(connect, reconnect_errors=(psycopg2.OperationalError, psycopg2.InterfaceError))
