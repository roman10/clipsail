"""Lossless, bounded storage for lab evidence; never changes a device or source.

Records retain the SHA256 of the ORIGINAL byte stream, including every TAR
header/padding/PAX byte. Objects share file-body chunks across archive layouts.
No garbage collection or source deletion is implicit in any operation.
"""
import bisect
import base64
import contextlib
import fcntl
import errno
import threading
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import stat
import struct
import tarfile
import tempfile
import zlib

CHUNK = 4 * 1024**2
GIB = 1024**3
MAGIC = b'CSEV1\0'
MAX_RECORD = 32 * 1024**2


def require(value, message):
    if not value:
        raise ValueError(message)


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':'),
                      ensure_ascii=False, allow_nan=False).encode()


def digest(body):
    return hashlib.sha256(body).hexdigest()


def identity(info):
    return (info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns,
            info.st_ctime_ns, info.st_mode, info.st_uid, info.st_gid)


def path(value):
    result = Path(value).absolute()
    require(result == result.resolve(), 'Canonical path without symlink components required')
    return result


@contextlib.contextmanager
def regular(value):
    name = path(value)
    fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    if not stat.S_ISREG(os.fstat(fd).st_mode):
        os.close(fd)
        raise ValueError('Regular file required')
    with os.fdopen(fd, 'rb') as stream:
        before = os.fstat(stream.fileno())
        require(stat.S_ISREG(before.st_mode), 'Regular file required')
        yield stream
        require(identity(before) == identity(os.fstat(stream.fileno())) ==
                identity(name.stat(follow_symlinks=False)), 'Input changed while read')


def file_sha(value):
    with regular(value) as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def strict(body):
    require(len(body) <= MAX_RECORD, 'Bounded record required')
    def pairs(items):
        out = {}
        for key, value in items:
            require(key not in out, 'Duplicate record key')
            out[key] = value
        return out
    return json.loads(body.decode('utf-8'), object_pairs_hook=pairs,
                      parse_constant=lambda _: require(False, 'Nonfinite JSON'))


def fsync_directory(directory):
    fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def publish(destination, body):
    """Durable exclusive publication. An existing record is never overwritten."""
    destination = path(destination)
    destination.parent.mkdir(parents=True, exist_ok=True)
    path(destination.parent)
    fd, temporary = tempfile.mkstemp(prefix='.evidence-', dir=destination.parent)
    try:
        with os.fdopen(fd, 'wb') as stream:
            stream.write(body)
            stream.flush()
            os.fsync(stream.fileno())
        os.link(temporary, destination, follow_symlinks=False)
        fsync_directory(destination.parent)
    finally:
        os.unlink(temporary)


def stream_ranges(stream, tar_aware):
    """Partition original bytes, aligning object boundaries to TAR file bodies."""
    size = os.fstat(stream.fileno()).st_size
    boundaries = [0]
    if tar_aware:
        with tarfile.open(fileobj=stream, mode='r:') as archive:
            for item in archive:
                require(item.sparse is None, 'Sparse TAR needs a separate reviewed reader')
                require(len(boundaries) < 500000, 'Bounded TAR layout')
                if item.isfile() and item.size:
                    start, end = item.offset_data, item.offset_data + item.size
                    require(boundaries[-1] <= start < end <= size, 'Ordered original TAR payload')
                    boundaries.extend((start, end))
    boundaries.append(size)
    return list(zip(boundaries, boundaries[1:]))


def survey(sources, *, tar_aware=False):
    """Read-only logical dedup estimate; never report APFS physical savings."""
    known, outcomes = {}, []
    for name in sources:
        original = path(name)
        with regular(original) as stream:
            intervals = stream_ranges(stream, tar_aware)
            stream.seek(0)
            whole, unique, shared, total = hashlib.sha256(), 0, 0, 0
            for start, end in intervals:
                require(stream.tell() == start, 'Survey exact stream offset')
                while stream.tell() < end:
                    body = stream.read(min(CHUNK, end - stream.tell()))
                    require(body, 'Truncated survey input')
                    total += len(body)
                    whole.update(body)
                    key = digest(body)
                    if key in known:
                        shared += len(body)
                    else:
                        unique += len(body)
                        known[key] = len(body)
            outcomes.append({'source': str(original), 'bytes': total,
                             'sha256': whole.hexdigest(), 'newLogicalObjectBytes': unique,
                             'sharedLogicalBytes': shared})
    return {'version': 1, 'archives': outcomes, 'uniqueLogicalBytes': sum(known.values()),
            'totalLogicalBytes': sum(item['bytes'] for item in outcomes),
            'sharedLogicalBytes': sum(item['sharedLogicalBytes'] for item in outcomes),
            'measuredPhysicalBytesReclaimed': 0, 'filesChanged': False}


class _WriterToken:
    # Opaque capability: only identity with a Store's active lease is accepted.
    __slots__ = ()


class Store:
    def __init__(self, root):
        self.root = path(root)
        self.root.mkdir(parents=True, exist_ok=True, mode=0o700)
        self.objects = self.root / 'objects'
        self.objects.mkdir(exist_ok=True, mode=0o700)
        path(self.objects)

    @contextlib.contextmanager
    def writer(self, *, reserve=GIB):
        require(type(reserve) is int and reserve >= GIB, 'Explicit >=1GiB writer reserve')
        require(getattr(self, '_writer_lease', None) is None, 'Writer reentry refused')
        name = self.root / 'writer.lock'
        fd = os.open(name, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
        previous_reserve = getattr(self, '_active_reserve', GIB)
        lease = None
        try:
            info = os.fstat(fd)
            require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1, 'Direct regular store lock')
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            require(path(name) == name and (info.st_dev, info.st_ino) ==
                    (name.stat(follow_symlinks=False).st_dev, name.stat(follow_symlinks=False).st_ino),
                    'Lock path joins held descriptor')
            token = _WriterToken()
            root = self.root.stat(follow_symlinks=False)
            lease = dict(token=token, pid=os.getpid(), thread=threading.get_ident(), fd=fd,
                         inode=(info.st_dev, info.st_ino), root=(root.st_dev, root.st_ino),
                         reserve=reserve, capture=False)
            self._writer_lease = lease
            self._active_reserve = reserve
            yield token
        finally:
            if lease is not None:
                self._writer_lease = None
            self._active_reserve = previous_reserve
            # Never close an unrelated descriptor that reused our fd number.
            try: current = os.fstat(fd)
            except OSError as error:
                if error.errno == errno.EBADF: raise ValueError('Writer descriptor was closed') from error
                raise
            require(lease is None or (current.st_dev, current.st_ino) == lease['inode'],
                    'Writer descriptor identity changed; foreign descriptor left open')
            os.close(fd)

    def _validate_writer(self, token, *, capturing=False):
        lease = getattr(self, '_writer_lease', None)
        require(type(token) is _WriterToken and lease is not None and token is lease['token'] and
                lease['pid'] == os.getpid() and lease['thread'] == threading.get_ident(),
                'Active same-Store/PID/thread writer capability required')
        require(capturing or not lease['capture'], 'Capture reentry refused')
        info = os.fstat(lease['fd']); name = path(self.root / 'writer.lock')
        actual = name.stat(follow_symlinks=False); root = self.root.stat(follow_symlinks=False)
        require(stat.S_ISREG(info.st_mode) and stat.S_ISREG(actual.st_mode) and info.st_nlink == 1 and
                (info.st_dev, info.st_ino) == lease['inode'] == (actual.st_dev, actual.st_ino) and
                (root.st_dev, root.st_ino) == lease['root'], 'Active lock descriptor/path/root identity')
        # A fresh open must be excluded. This never releases/reacquires the
        # owner's descriptor: an unlocked lease is refused, not repaired.
        probe = os.open(name, os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK)
        try:
            require((os.fstat(probe).st_dev, os.fstat(probe).st_ino) == lease['inode'], 'Stable probe inode')
            try: fcntl.flock(probe, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError as error:
                require(error.errno in (errno.EACCES, errno.EAGAIN), 'Actual exclusive lock refusal')
            else: raise ValueError('Writer lock no longer held; no automatic reacquisition')
        finally: os.close(probe)
        return lease

    def writer_reserve(self, token):
        """Validate an explicit held capability before starting a capture child."""
        return self._validate_writer(token)['reserve']

    @contextlib.contextmanager
    def _capture_writer(self, token, *, reserve):
        require(type(reserve) is int and reserve >= GIB, 'Explicit capture reserve')
        if token is None:
            with self.writer(reserve=reserve) as owned:
                with self._capture_writer(owned, reserve=reserve) as effective:
                    yield effective
            return
        lease = self._validate_writer(token)
        previous = self._active_reserve
        effective = max(reserve, lease['reserve'], previous)
        lease['capture'] = True; self._active_reserve = effective
        try:
            yield effective
        finally:
            try: self._validate_writer(token, capturing=True)
            finally:
                self._active_reserve = previous
                lease['capture'] = False

    def object_path(self, key):
        require(type(key) is str and len(key) == 64 and
                all(c in '0123456789abcdef' for c in key), 'SHA256 object key')
        return self.objects / key

    def read_object(self, key, expected_size):
        require(type(expected_size) is int and 0 < expected_size <= CHUNK, 'Bounded object size')
        with regular(self.object_path(key)) as stream:
            encoded = stream.read(CHUNK + 128)
            require(not stream.read(1), 'Bounded stored object')
        require(encoded[:6] == MAGIC and len(encoded) >= 15, 'Object framing')
        size, codec = struct.unpack('>QB', encoded[6:15])
        require(size == expected_size and codec in (0, 1), 'Object size/codec')
        if codec == 0:
            body = encoded[15:]
        else:
            decoder = zlib.decompressobj()
            body = decoder.decompress(encoded[15:], expected_size + 1)
            require(decoder.eof and not decoder.unused_data and not decoder.unconsumed_tail,
                    'Complete bounded compressed object')
        require(len(body) == size and digest(body) == key, 'Object content SHA256')
        return body

    def put_object(self, body):
        require(0 < len(body) <= CHUNK, 'Bounded object body')
        key = digest(body)
        target = self.object_path(key)
        if target.exists() or target.is_symlink():
            self.read_object(key, len(body))
            return {'sha256': key, 'bytes': len(body)}, 0
        compressed = zlib.compress(body, level=3)
        codec = int(len(compressed) < len(body))
        payload = compressed if codec else body
        encoded = MAGIC + struct.pack('>QB', len(body), codec) + payload
        # Existing objects allocate nothing. Missing objects must each preserve
        # the live reserve plus room for the bounded final/failed record.
        admission(self.root, len(encoded) + MAX_RECORD,
                  reserve=getattr(self, '_active_reserve', GIB))
        publish(target, encoded)
        self.read_object(key, len(body))
        return {'sha256': key, 'bytes': len(body)}, len(encoded)

    def ingest(self, source, record, *, tar_aware=False, reserve=GIB):
        """No extraction/full staging copy; TAR body boundaries improve sharing."""
        source, record = path(source), path(record)
        require(source != record and not record.exists(), 'New distinct record required')
        with self.writer(reserve=reserve), regular(source) as stream:
            original = identity(os.fstat(stream.fileno()))
            size = original[2]
            intervals = stream_ranges(stream, tar_aware)
            stream.seek(0)
            whole = hashlib.sha256()
            chunks, offsets, missing = [], [], {}
            for start, end in intervals:
                require(stream.tell() == start, 'Exact original stream offset')
                remaining = end - start
                while remaining:
                    body = stream.read(min(CHUNK, remaining))
                    require(body, 'Source truncated')
                    whole.update(body)
                    entry = {'sha256': digest(body), 'bytes': len(body)}
                    offsets.append(stream.tell() - len(body))
                    chunks.append(entry)
                    target = self.object_path(entry['sha256'])
                    if target.exists() or target.is_symlink():
                        self.read_object(entry['sha256'], entry['bytes'])
                    else:
                        missing[entry['sha256']] = entry['bytes'] + 15
                    remaining -= len(body)
            require(stream.tell() == size and not stream.read(1), 'Exact full source byte count')
            manifest = {'version': 1, 'kind': 'original-byte-stream', 'bytes': size,
                        'sha256': whole.hexdigest(), 'chunks': chunks}
            require(len(canonical(manifest)) <= MAX_RECORD, 'Bounded archive record')
            # The plan counts only distinct absent objects; an identical second
            # archive does not need another archive-sized admission reservation.
            estimated = sum(missing.values()) + len(canonical(manifest)) + 65536
            admission(self.root, estimated, reserve=reserve)
            added = 0
            for offset, entry in zip(offsets, chunks):
                stream.seek(offset)
                body = stream.read(entry['bytes'])
                require(len(body) == entry['bytes'] and digest(body) == entry['sha256'],
                        'Source body changed between plan and storage')
                _, written = self.put_object(body)
                added += written
            require(original == identity(os.fstat(stream.fileno())) ==
                    identity(source.stat(follow_symlinks=False)), 'Source stable before publication')
            # Independent store replay before a successful receipt is published.
            self.verify_manifest(manifest)
            publish(record, canonical(manifest) + b'\n')
            return {'sourceBytes': size, 'newObjectBytes': added,
                    'sha256': manifest['sha256'], 'recordSHA256': file_sha(record),
                    'sourceRetained': True}

    def capture(self, stream, record, *, maximum_bytes, reserve=GIB):
        """Store a raw command/stdin stream directly, with bounded memory/disk.

        The caller must separately retain command status; this is storage, not
        native acceptance. Identical full-stream chunks share across captures.
        Seekable TAR imports additionally share member bodies across layouts.
        """
        require(type(maximum_bytes) is int and maximum_bytes >= 0, 'Explicit capture ceiling')
        record = path(record)
        partial = record.with_name(record.name + '.partial.json')
        require(not record.exists() and not record.is_symlink() and
                not partial.exists() and not partial.is_symlink(), 'New capture, no replay')
        with self.writer(reserve=reserve):
            # maximum_bytes bounds input, not duplicate disk allocation. Each
            # missing object is admitted separately before its durable write.
            admission(self.root, CHUNK * 2 + MAX_RECORD, reserve=reserve)
            chunks, total, whole = [], 0, hashlib.sha256()
            try:
                while True:
                    body = stream.read(min(CHUNK, maximum_bytes - total + 1))
                    if not body:
                        break
                    total += len(body)
                    require(len(chunks) < 100000, 'Bounded capture record membership')
                    entry, _ = self.put_object(body)
                    chunks.append(entry)
                    whole.update(body)
                    require(total <= maximum_bytes, 'Capture exceeded admitted ceiling')
                manifest = {'version': 1, 'kind': 'original-byte-stream', 'bytes': total,
                            'sha256': whole.hexdigest(), 'chunks': chunks}
                self.verify_manifest(manifest)
                publish(record, canonical(manifest) + b'\n')
                return manifest
            except BaseException as error:
                # Preserve failed observations under an explicitly incomplete
                # wrapper. It cannot pass the normal archive record validator.
                prefix = {'version': 1, 'kind': 'original-byte-stream',
                          'bytes': sum(item['bytes'] for item in chunks),
                          'sha256': whole.hexdigest(), 'chunks': chunks}
                remaining = total - prefix['bytes']
                failed = partial_record(prefix, total, body[-remaining:] if remaining else b'', error)
                publish(partial, canonical(failed) + b'\n')
                raise

    def capture_tar(self, stream, record, *, maximum_bytes, reserve=GIB, writer=None):
        """Stream TAR directly into member-aligned objects, no full staging TAR.

        tarfile supplies actual PAX/GNU name/size offsets; original header bytes
        are retained verbatim. A malformed/oversized stream retains a distinctly
        incomplete prefix, and cannot publish a normal archive record.
        """
        require(type(maximum_bytes) is int and maximum_bytes >= 0, 'Explicit TAR capture ceiling')
        record = path(record)
        partial = record.with_name(record.name + '.partial.json')
        require(not any(p.exists() or p.is_symlink() for p in (record, partial)), 'New TAR capture only')
        with self._capture_writer(writer, reserve=reserve) as effective_reserve:
            admission(self.root, CHUNK * 2 + MAX_RECORD, reserve=effective_reserve)
            recorder = TarRecorder(self, stream, maximum_bytes)
            try:
                with tarfile.open(fileobj=recorder, mode='r|') as archive:
                    for item in archive:
                        require(item.sparse is None, 'Sparse TAR needs a separate reviewed reader')
                        recorder.boundary(item.offset_data)
                        recorder.body_until = item.offset_data + item.size
                        recorder.drain_body()
                recorder.finish()
                manifest = recorder.manifest()
                self.verify_manifest(manifest)
                publish(record, canonical(manifest) + b'\n')
                return manifest
            except BaseException as error:
                try: recorder.flush_pending()
                except BaseException: pass  # retain already-read tail inside the bounded failed record
                failed = partial_record(recorder.manifest(), recorder.received,
                                        bytes(recorder.pending), error)
                publish(partial, canonical(failed) + b'\n')
                raise

    def verify_partial(self, record, expected_sha256):
        with regular(record) as stream:
            body = stream.read(MAX_RECORD + 1)
        require(digest(body) == expected_sha256, 'Exact partial record SHA256')
        value = strict(body)
        require(type(value) is dict and set(value) ==
                {'version', 'complete', 'inputBytesRead', 'errorType', 'storedPrefix', 'unstoredTail'} and
                type(value['version']) is int and value['version'] == 1 and
                value['complete'] is False and type(value['inputBytesRead']) is int and
                type(value['errorType']) is str, 'Explicit incomplete-capture wrapper')
        prefix = self.verify_manifest(value['storedPrefix'])
        tail_fact = value['unstoredTail']
        require(type(tail_fact) is dict and set(tail_fact) == {'bytes', 'sha256', 'base64'} and
                type(tail_fact['bytes']) is int and 0 <= tail_fact['bytes'] <= CHUNK * 2,
                'Bounded uncommitted failed-capture tail')
        tail = base64.b64decode(tail_fact['base64'], validate=True)
        require(len(tail) == tail_fact['bytes'] and digest(tail) == tail_fact['sha256'] and
                value['inputBytesRead'] == prefix['bytes'] + len(tail), 'Every received failed-stream byte retained')
        return {'complete': False, 'storedPrefixBytes': prefix['bytes'],
                'storedPrefixSHA256': prefix['sha256'], 'inputBytesRead': value['inputBytesRead'],
                'unstoredTailBytes': len(tail), 'unstoredTailSHA256': digest(tail)}

    def manifest(self, record, expected_sha256=None):
        with regular(record) as stream:
            body = stream.read(MAX_RECORD + 1)
        if expected_sha256 is not None:
            require(digest(body) == expected_sha256, 'Exact retained record SHA256')
        manifest = strict(body)
        validate_manifest(manifest)
        return manifest

    def open(self, record, expected_sha256=None):
        return StoredReader(self, self.manifest(record, expected_sha256))

    def verify_manifest(self, manifest):
        validate_manifest(manifest)
        whole = hashlib.sha256()
        for item in manifest['chunks']:
            whole.update(self.read_object(item['sha256'], item['bytes']))
        require(whole.hexdigest() == manifest['sha256'], 'Exact original whole-stream SHA256')
        return {'bytes': manifest['bytes'], 'sha256': manifest['sha256']}

    def verify(self, record, expected_sha256=None):
        return self.verify_manifest(self.manifest(record, expected_sha256))

    def replicate(self, record, destination_store, destination_record, expected_sha256):
        """Copy exact records/objects, preserving member alignment and source."""
        manifest = self.manifest(record, expected_sha256)
        self.verify_manifest(manifest)
        destination_record = path(destination_record)
        require(not destination_record.exists() and not destination_record.is_symlink(),
                'New cold-storage record only')
        with regular(record) as stream:
            original_record = stream.read(MAX_RECORD + 1)
        require(digest(original_record) == expected_sha256, 'Source record stable before replication')
        with destination_store.writer():
            seen = set()
            for item in manifest['chunks']:
                if item['sha256'] not in seen:
                    destination_store.put_object(self.read_object(item['sha256'], item['bytes']))
                    seen.add(item['sha256'])
            destination_store.verify_manifest(manifest)
            publish(destination_record, original_record)
        require(destination_store.verify(destination_record, expected_sha256) == self.verify(record, expected_sha256),
                'Independent destination/source full-stream equality')
        return {'sha256':manifest['sha256'], 'bytes':manifest['bytes'],
                'destinationRecordSHA256':expected_sha256, 'sourceRetained':True}

    def export(self, record, destination, *, expected_sha256=None):
        manifest = self.manifest(record, expected_sha256)
        destination = path(destination)
        require(not destination.exists() and not destination.is_symlink(), 'Never replace an existing artifact')
        admission(destination.parent, manifest['bytes'], reserve=GIB)
        # Failed partial exports stay under a distinguishable temporary name.
        fd, temporary = tempfile.mkstemp(prefix='.evidence-export-', dir=destination.parent)
        with os.fdopen(fd, 'wb') as output, StoredReader(self, manifest) as source:
            shutil.copyfileobj(source, output, CHUNK)
            output.flush()
            os.fsync(output.fileno())
        require(file_sha(temporary) == manifest['sha256'], 'Export whole-stream identity')
        os.link(temporary, destination, follow_symlinks=False)
        fsync_directory(destination.parent)
        os.unlink(temporary)
        return manifest['sha256']


def validate_manifest(value):
    require(type(value) is dict and set(value) == {'version', 'kind', 'bytes', 'sha256', 'chunks'}
            and type(value['version']) is int and value['version'] == 1 and
            value['kind'] == 'original-byte-stream' and type(value['bytes']) is int and
            value['bytes'] >= 0 and type(value['chunks']) is list, 'Exact stream record schema')
    keys = [value['sha256']]
    total = 0
    for item in value['chunks']:
        require(type(item) is dict and set(item) == {'sha256', 'bytes'} and
                type(item['bytes']) is int and 0 < item['bytes'] <= CHUNK, 'Exact bounded chunk schema')
        keys.append(item['sha256'])
        total += item['bytes']
    require(all(type(key) is str and len(key) == 64 and
                all(c in '0123456789abcdef' for c in key) for key in keys), 'Record SHA256 keys')
    require(total == value['bytes'], 'Full byte membership')


class StoredReader(io.RawIOBase):
    """Seekable TAR-compatible view. At most one object body is cached."""
    def __init__(self, store, manifest):
        super().__init__()
        validate_manifest(manifest)
        self.store, self.manifest, self.position = store, manifest, 0
        self.offsets = [0]
        for item in manifest['chunks']:
            self.offsets.append(self.offsets[-1] + item['bytes'])
        self.cached = (-1, b'')

    def readable(self): return True
    def seekable(self): return True
    def tell(self): self._checkClosed(); return self.position

    def seek(self, offset, whence=0):
        self._checkClosed()
        require(type(offset) is int and whence in (0, 1, 2), 'Integer supported seek')
        position = offset + (self.position if whence == 1 else self.manifest['bytes'] if whence == 2 else 0)
        require(position >= 0, 'Nonnegative seek')
        self.position = position
        return position

    def readinto(self, buffer):
        self._checkClosed()
        view, copied = memoryview(buffer).cast('B'), 0
        while copied < len(view) and self.position < self.manifest['bytes']:
            index = bisect.bisect_right(self.offsets, self.position) - 1
            if self.cached[0] != index:
                item = self.manifest['chunks'][index]
                self.cached = (index, self.store.read_object(item['sha256'], item['bytes']))
            inside = self.position - self.offsets[index]
            amount = min(len(view) - copied, len(self.cached[1]) - inside)
            view[copied:copied + amount] = self.cached[1][inside:inside + amount]
            copied += amount
            self.position += amount
        return copied


class TarRecorder:
    """Bounded recording reader used by stdlib's forward-only TAR parser."""
    def __init__(self, store, source, maximum):
        self.store, self.source, self.maximum = store, source, maximum
        self.pending, self.chunks = bytearray(), []
        self.received = self.committed = 0
        self.body_until = None
        self.whole = hashlib.sha256()

    def emit(self, amount):
        require(0 < amount <= CHUNK and amount <= len(self.pending), 'Bounded original segment')
        require(len(self.chunks) < 100000, 'Bounded TAR record membership')
        body = bytes(self.pending[:amount])
        entry, _ = self.store.put_object(body)
        self.chunks.append(entry)
        self.whole.update(body)
        del self.pending[:amount]
        self.committed += amount

    def boundary(self, offset):
        require(self.committed <= offset <= self.received, 'Actual parser header offset')
        while self.committed < offset:
            self.emit(min(CHUNK, offset - self.committed))

    def drain_body(self):
        if self.body_until is None:
            return
        require(self.body_until >= self.committed, 'Monotonic original payload')
        while self.committed < self.body_until:
            available = min(len(self.pending), self.body_until - self.committed)
            if available < CHUNK and self.received < self.body_until:
                break
            if not available:
                break
            self.emit(min(CHUNK, available))
        if self.committed == self.body_until:
            self.body_until = None

    def read(self, count):
        require(type(count) is int and 0 <= count <= CHUNK, 'Bounded TAR parser read')
        body = self.source.read(min(count, self.maximum - self.received + 1))
        self.pending.extend(body)
        self.received += len(body)
        require(self.received <= self.maximum, 'TAR capture exceeded admitted ceiling')
        self.drain_body()
        require(len(self.pending) <= CHUNK + 10240, 'Bounded unplanned TAR metadata/prefetch')
        return body

    def flush_pending(self):
        while self.pending:
            self.emit(min(CHUNK, len(self.pending)))

    def finish(self):
        # Preserve terminal padding and any actual trailing bytes, too.
        self.flush_pending()
        while True:
            body = self.source.read(min(CHUNK, self.maximum - self.received + 1))
            if not body:
                break
            self.pending.extend(body)
            self.received += len(body)
            require(self.received <= self.maximum, 'TAR capture exceeded admitted ceiling')
            self.flush_pending()
        require(self.committed == self.received, 'Every received original byte retained')

    def manifest(self):
        return {'version': 1, 'kind': 'original-byte-stream', 'bytes': self.committed,
                'sha256': self.whole.hexdigest(), 'chunks': self.chunks}


def partial_record(prefix, received, tail, error):
    require(len(tail) <= CHUNK * 2 and prefix['bytes'] + len(tail) == received,
            'Every received failure byte retained in prefix plus bounded tail')
    return {'version': 1, 'complete': False, 'inputBytesRead': received,
            'errorType': type(error).__name__, 'storedPrefix': prefix,
            'unstoredTail': {'bytes': len(tail), 'sha256': digest(tail),
                             'base64': base64.b64encode(tail).decode('ascii')}}


def admission(directory, estimated_new_bytes, *, reserve=GIB, build=False):
    """Reserve survives the worst-case additional allocation; do not lower guards."""
    require(type(estimated_new_bytes) is int and estimated_new_bytes >= 0 and
            type(reserve) is int and reserve >= GIB, 'Explicit bounded peak and >=1GiB reserve')
    required = max(5 * GIB if build else GIB, estimated_new_bytes + reserve)
    free = shutil.disk_usage(path(directory)).free
    require(free >= required, f'Insufficient peak headroom: need {required}, available {free}')
    return {'estimatedNewBytes': estimated_new_bytes, 'reserveBytes': reserve,
            'requiredFreeBytes': required, 'observedFreeBytes': free}
