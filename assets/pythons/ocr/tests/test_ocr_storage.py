"""ocr_storage: reads a stored version, saves the searchable copy as a NEW version of the same key, never deletes."""
import io
import os
import sys
from datetime import datetime, timedelta

import pytest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)

from ocr_storage import FileChanged, OcrStorage, StorageError  # noqa: E402

T0 = datetime(2026, 1, 1)


class FakeS3:
    """Enough of a boto3 S3 client: versions per key, versioning switch, and a record of every call."""

    def __init__(self, versioning='Enabled'):
        self.versioning = versioning
        self.objects = {}          # key -> list of (version_id, bytes, when), oldest first
        self.calls = []
        self.next_id = 0
        self.fail_put = None

    def add(self, key, data, minutes=0):
        self.next_id += 1
        vid = f'v{self.next_id}'
        self.objects.setdefault(key, []).append((vid, data, T0 + timedelta(minutes=minutes or self.next_id)))
        return vid

    def get_bucket_versioning(self, Bucket):
        self.calls.append(('get_bucket_versioning', Bucket))
        return {'Status': self.versioning} if self.versioning else {}

    def list_object_versions(self, Bucket, Prefix, **kw):
        self.calls.append(('list_object_versions', Prefix))
        out = []
        for key, vs in self.objects.items():
            if key.startswith(Prefix):
                newest = max(vs, key=lambda v: v[2])[0]
                out += [{'Key': key, 'VersionId': v, 'IsLatest': v == newest, 'LastModified': when} for v, _, when in vs]
        out.sort(key=lambda v: v['LastModified'], reverse=True)
        return {'IsTruncated': False, 'Versions': out}

    def get_object(self, Bucket, Key, VersionId):
        self.calls.append(('get_object', Key, VersionId))
        for v, data, _ in self.objects.get(Key, []):
            if v == VersionId:
                return {'Body': io.BytesIO(data)}
        raise KeyError('NoSuchVersion')

    def put_object(self, Bucket, Key, Body, ContentType, ContentLength):
        self.calls.append(('put_object', Key, ContentType, ContentLength))
        if self.fail_put:
            raise self.fail_put
        data = Body.read()
        if self.versioning != 'Enabled':
            return {}
        vid = self.add(Key, data, minutes=10_000 + self.next_id)
        return {'VersionId': vid}

    def __getattr__(self, name):           # delete_object, delete_objects, copy_object ... must never be called
        raise AssertionError(f'storage call not allowed: {name}')


@pytest.fixture
def s3():
    c = FakeS3()
    c.add('doc/a.pdf', b'%PDF original')
    c.add('doc/a.pdf', b'%PDF stamped')
    c.add('doc/a.pdf.bak', b'other key')
    return c


def test_versions_of_the_exact_key_only(s3):
    st = OcrStorage(s3, 'bkt')
    assert st.oldest_version('doc/a.pdf') == 'v1'
    assert st.latest_version('doc/a.pdf') == 'v2'
    assert st.oldest_version('doc/none.pdf') is None


def test_download_reads_the_given_version_into_a_new_file(s3, tmp_path):
    st = OcrStorage(s3, 'bkt')
    dest = tmp_path / 'sub' / 'source.pdf'
    st.download('doc/a.pdf', 'v1', dest)
    assert dest.read_bytes() == b'%PDF original'
    assert ('get_object', 'doc/a.pdf', 'v1') in s3.calls


def test_download_failure_leaves_no_partial_file(s3, tmp_path):
    st = OcrStorage(s3, 'bkt')
    dest = tmp_path / 'source.pdf'
    with pytest.raises(StorageError):
        st.download('doc/a.pdf', 'nope', dest)
    assert not dest.exists()
    assert not list(tmp_path.iterdir())


def test_upload_adds_a_new_version_and_keeps_every_old_one(s3, tmp_path):
    st = OcrStorage(s3, 'bkt')
    out = tmp_path / 'searchable.pdf'
    out.write_bytes(b'%PDF searchable')
    vid = st.upload_new_version('doc/a.pdf', out, expected_latest='v2')
    assert vid == 'v4'
    assert [v for v, _, _ in s3.objects['doc/a.pdf']] == ['v1', 'v2', 'v4']
    put = [c for c in s3.calls if c[0] == 'put_object'][0]
    assert put == ('put_object', 'doc/a.pdf', 'application/pdf', len(b'%PDF searchable'))


def test_upload_refuses_when_the_file_changed_since_it_was_read(s3, tmp_path):
    st = OcrStorage(s3, 'bkt')
    out = tmp_path / 'searchable.pdf'
    out.write_bytes(b'%PDF searchable')
    s3.add('doc/a.pdf', b'%PDF replaced meanwhile', minutes=500)
    with pytest.raises(FileChanged):
        st.upload_new_version('doc/a.pdf', out, expected_latest='v2')
    assert not [c for c in s3.calls if c[0] == 'put_object']


@pytest.mark.parametrize('status', ['Suspended', None])
def test_upload_refuses_without_versioning_because_it_would_overwrite_the_original(tmp_path, status):
    s3 = FakeS3(versioning=status)
    s3.add('doc/a.pdf', b'%PDF original')
    st = OcrStorage(s3, 'bkt')
    out = tmp_path / 'searchable.pdf'
    out.write_bytes(b'%PDF')
    with pytest.raises(StorageError, match='versioning'):
        st.upload_new_version('doc/a.pdf', out, expected_latest='v1')
    assert not [c for c in s3.calls if c[0] == 'put_object']


def test_upload_without_a_version_id_in_the_answer_is_an_error(s3, tmp_path, monkeypatch):
    st = OcrStorage(s3, 'bkt')
    out = tmp_path / 'searchable.pdf'
    out.write_bytes(b'%PDF')
    monkeypatch.setattr(s3, 'put_object', lambda **kw: {'VersionId': 'null'})
    with pytest.raises(StorageError, match='version'):
        st.upload_new_version('doc/a.pdf', out, expected_latest='v2')


def test_storage_errors_are_wrapped(s3, tmp_path):
    st = OcrStorage(s3, 'bkt')
    out = tmp_path / 'searchable.pdf'
    out.write_bytes(b'%PDF')
    s3.fail_put = RuntimeError('503 SlowDown')
    with pytest.raises(StorageError, match='SlowDown'):
        st.upload_new_version('doc/a.pdf', out, expected_latest='v2')


def test_the_class_has_no_way_to_delete():
    assert not [n for n in dir(OcrStorage) if 'delete' in n.lower() or 'remove' in n.lower()]
