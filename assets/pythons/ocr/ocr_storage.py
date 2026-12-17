"""Storage for the OCR worker (S3-compatible: DigitalOcean Spaces, MinIO).

Decision D1 (owner 2026-12-16): the original stays as it is. The worker reads one stored version of a document and
saves the searchable copy as a NEW version of the same key. This module has no way to delete or overwrite anything:
it refuses to save when the bucket does not keep versions (a put would replace the original), and when the document
changed after it was read (a replacement or a pagination stamp would otherwise be hidden under an older copy).
"""
import os
from pathlib import Path


class StorageError(Exception):
    pass


class FileChanged(StorageError):
    pass


class OcrStorage:
    def __init__(self, client, bucket):
        self.client = client
        self.bucket = bucket
        self._versioning_ok = False

    def versions(self, key):
        """Every version of exactly `key` (a listing of 'a.pdf' also returns 'a.pdf.bak'), newest first."""
        found, marker, vmarker = [], None, None
        try:
            while True:
                kw = {'Bucket': self.bucket, 'Prefix': key}
                if marker:
                    kw.update(KeyMarker=marker, VersionIdMarker=vmarker)
                page = self.client.list_object_versions(**kw)
                found += [v for v in page.get('Versions', []) if v.get('Key') == key]
                if not page.get('IsTruncated') or not page.get('NextKeyMarker'):
                    break
                marker, vmarker = page['NextKeyMarker'], page.get('NextVersionIdMarker')
        except Exception as error:
            raise StorageError(f'cannot list the versions of the file: {error}') from error
        return sorted(found, key=lambda v: v['LastModified'], reverse=True)

    def latest_version(self, key):
        vs = self.versions(key)
        latest = [v for v in vs if v.get('IsLatest')] or vs[:1]
        return latest[0]['VersionId'] if latest else None

    def oldest_version(self, key):
        vs = self.versions(key)
        return vs[-1]['VersionId'] if vs else None

    def download(self, key, version_id, dest):
        """Writes that version to `dest` (through a .part file, so a failed download leaves nothing behind)."""
        dest = Path(dest)
        dest.parent.mkdir(parents=True, exist_ok=True)
        part = dest.with_name(dest.name + '.part')
        try:
            body = self.client.get_object(Bucket=self.bucket, Key=key, VersionId=version_id)['Body']
            with open(part, 'wb') as f:
                while True:
                    chunk = body.read(1024 * 1024)
                    if not chunk:
                        break
                    f.write(chunk)
            os.replace(part, dest)
        except Exception as error:
            part.unlink(missing_ok=True)
            raise StorageError(f'cannot read the file from storage: {error}') from error

    def _require_versioning(self):
        if self._versioning_ok:
            return
        try:
            status = self.client.get_bucket_versioning(Bucket=self.bucket).get('Status')
        except Exception as error:
            raise StorageError(f'cannot check that storage keeps versions: {error}') from error
        if status != 'Enabled':
            raise StorageError('storage does not keep versions (versioning is off): saving would overwrite the '
                               'original, so nothing was saved')
        self._versioning_ok = True

    def upload_new_version(self, key, path, expected_latest):
        """Saves `path` as a new version of `key` and answers its version id. Refuses (FileChanged) when the newest
        version is no longer `expected_latest`, the one that was newest when the document was read."""
        self._require_versioning()
        latest = self.latest_version(key)
        if latest != expected_latest:
            raise FileChanged('the file changed while OCR was reading it (replaced or paginated); run OCR again')
        path = Path(path)
        try:
            with open(path, 'rb') as body:
                answer = self.client.put_object(Bucket=self.bucket, Key=key, Body=body,
                                                ContentType='application/pdf', ContentLength=path.stat().st_size)
        except Exception as error:
            raise StorageError(f'cannot save the searchable copy: {error}') from error
        vid = (answer or {}).get('VersionId')
        if not vid or vid == 'null':
            raise StorageError('storage gave no version id for the searchable copy')
        return vid


def storage_from_env(env=None):
    """The same settings as the Node apps: DO_SPACES_ENDPOINT / _KEY / _SECRET / _BUCKET_NAME (DO_S3=MINIO: path style)."""
    import boto3
    from botocore.config import Config
    env = os.environ if env is None else env
    missing = [n for n in ('DO_SPACES_ENDPOINT', 'DO_SPACES_KEY', 'DO_SPACES_SECRET', 'DO_SPACES_BUCKET_NAME') if not env.get(n)]
    if missing:
        raise StorageError('storage settings missing: ' + ', '.join(missing))
    style = 'path' if env.get('DO_S3') == 'MINIO' else 'virtual'
    client = boto3.client('s3', endpoint_url=env['DO_SPACES_ENDPOINT'], aws_access_key_id=env['DO_SPACES_KEY'],
                          aws_secret_access_key=env['DO_SPACES_SECRET'], region_name=env.get('DO_SPACES_REGION') or 'sgp1',
                          config=Config(s3={'addressing_style': style}, retries={'max_attempts': 5, 'mode': 'standard'}))
    return OcrStorage(client, env['DO_SPACES_BUCKET_NAME'])
