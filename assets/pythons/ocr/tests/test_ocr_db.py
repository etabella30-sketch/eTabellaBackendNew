"""ocr_db: calls only the et_ocr3_* procedures, with parameters (never SQL text built from values)."""
import json
import os
import sys

import pytest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)

from ocr_db import OcrDb  # noqa: E402


class LostConnection(Exception):
    pass


class FakeCursor:
    def __init__(self, conn):
        self.conn = conn
        self.description = None
        self._rows = []

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False

    def execute(self, sql, params=None):
        self.conn.executed.append((sql, params))
        if self.conn.fail_next:
            err, self.conn.fail_next = self.conn.fail_next, None
            raise err
        if sql.startswith('FETCH'):
            cols, rows = self.conn.answer
            self.description = [(c,) for c in cols]
            self._rows = rows

    def fetchall(self):
        return self._rows


class FakeConn:
    def __init__(self, answer=(('msg', 'value'), [(1, 'OK')])):
        self.answer = answer
        self.executed = []
        self.commits = 0
        self.rollbacks = 0
        self.closed = False
        self.fail_next = None

    def cursor(self):
        return FakeCursor(self)

    def commit(self):
        self.commits += 1

    def rollback(self):
        self.rollbacks += 1

    def close(self):
        self.closed = True


def make(conns):
    made = []

    def connect():
        c = conns.pop(0)
        made.append(c)
        return c
    return OcrDb(connect, reconnect_errors=(LostConnection,)), made


def test_call_runs_the_procedure_with_json_parameters_and_fetches_the_cursor():
    db, made = make([FakeConn((('msg', 'nJobid'), [(1, 'j1')]))])
    rows = db.call('ocr3_claim', {'cWorker': "w1'; drop table x; --"})
    assert rows == [{'msg': 1, 'nJobid': 'j1'}]
    sql, params = made[0].executed[0]
    assert sql == 'SELECT public.et_ocr3_claim(%s::json, %s)'
    assert json.loads(params[0]) == {'cWorker': "w1'; drop table x; --"}
    assert made[0].executed[1][0] == 'FETCH ALL IN "ocr3c"'
    assert made[0].commits == 1


def test_only_the_ocr3_procedures_can_be_called():
    db, _ = make([FakeConn()])
    with pytest.raises(ValueError):
        db.call('process_cancel', {})
    with pytest.raises(ValueError):
        db.call('ocr3_claim(); drop table x', {})


def test_reconnects_once_after_a_lost_connection():
    first, second = FakeConn(), FakeConn((('msg',), [(0,)]))
    first.fail_next = LostConnection('server closed the connection')
    db, made = make([first, second])
    assert db.one('ocr3_claim', {'cWorker': 'w1'}) == {'msg': 0}
    assert first.closed and len(made) == 2


def test_other_errors_roll_back_and_are_raised():
    conn = FakeConn()
    conn.fail_next = RuntimeError('syntax error')
    db, _ = make([conn])
    with pytest.raises(RuntimeError):
        db.call('ocr3_claim', {'cWorker': 'w1'})
    assert conn.rollbacks == 1


def test_values_that_json_cannot_write_are_sent_as_text():
    from decimal import Decimal
    db, made = make([FakeConn()])
    db.call('ocr3_progress', {'nConf': Decimal('96.5')})
    assert json.loads(made[0].executed[0][1][0]) == {'nConf': '96.5'}


def test_one_answers_an_empty_dict_when_no_row():
    db, _ = make([FakeConn((('msg',), []))])
    assert db.one('ocr3_claim', {'cWorker': 'w1'}) == {}
