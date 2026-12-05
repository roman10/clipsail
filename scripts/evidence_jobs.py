"""Verified build reuse and owned scratch lifecycle for evidence-producing jobs."""
import base64
import ctypes
import os
from pathlib import Path
import shutil
import stat
import subprocess
import tempfile
import time
import select
import signal
import uuid

# Support both existing script entry points and package callers such as the
# common preservation inventory adapter. Each mode resolves its own sibling.
if __package__:
    from .evidence_storage import (GIB, Store, admission, canonical, digest, file_sha,
                                  identity, path, publish, regular, require, strict)
else:
    from evidence_storage import (GIB, Store, admission, canonical, digest, file_sha,
                                  identity, path, publish, regular, require, strict)


def xattrs(value):
    """Include raw extended attributes; macOS Python may omit os.listxattr."""
    if hasattr(os, 'listxattr'):
        values = {name:os.getxattr(value,name,follow_symlinks=False)
                  for name in os.listxattr(value,follow_symlinks=False)}
    else:
        require(os.uname().sysname == 'Darwin', 'Extended attribute reader required')
        # Signatures/constants from the installed SDK's sys/xattr.h.
        libc = ctypes.CDLL(None, use_errno=True)
        libc.listxattr.argtypes = [ctypes.c_char_p,ctypes.c_void_p,ctypes.c_size_t,ctypes.c_int]
        libc.listxattr.restype = ctypes.c_ssize_t
        libc.getxattr.argtypes = [ctypes.c_char_p,ctypes.c_char_p,ctypes.c_void_p,
                                 ctypes.c_size_t,ctypes.c_uint32,ctypes.c_int]
        libc.getxattr.restype = ctypes.c_ssize_t
        encoded = os.fsencode(value)
        options = 0x0001 | 0x0020  # NOFOLLOW and SHOWCOMPRESSION
        def checked(count):
            if count < 0:
                code = ctypes.get_errno()
                raise OSError(code, os.strerror(code), str(value))
            require(count <= 1024**2, 'Bounded extended-attribute metadata')
            return count
        size = checked(libc.listxattr(encoded,None,0,options))
        buffer = ctypes.create_string_buffer(size)
        actual = checked(libc.listxattr(encoded,buffer,size,options))
        require(actual == size, 'Stable attribute-name byte count')
        names = buffer.raw[:actual].split(b'\0')[:-1] if actual else []
        values = {}
        for name in names:
            amount = checked(libc.getxattr(encoded,name,None,0,0,options))
            result = ctypes.create_string_buffer(amount)
            received = checked(libc.getxattr(encoded,name,result,amount,0,options))
            require(received == amount, 'Stable extended-attribute size')
            values[os.fsdecode(name)] = result.raw[:received]
    require(all(len(body) <= 1024**2 for body in values.values()), 'Bounded attribute values')
    return {name:base64.b64encode(body).decode('ascii') for name,body in values.items()}


def inventory(root):
    """Full bundle membership and metadata; record links without traversing them."""
    root = path(root)
    require(root.is_dir(), 'Real retained product directory')
    result = {}
    for current, directories, files in os.walk(root, followlinks=False):
        for name in ['.'] if Path(current) == root else []:
            info = root.stat()
            result[name] = {'type': 'directory', 'mode': stat.S_IMODE(info.st_mode),
                            'uid':info.st_uid, 'gid':info.st_gid, 'mtimeNs':info.st_mtime_ns,
                            'flags':getattr(info, 'st_flags', 0),
                            'xattrs':xattrs(root)}
        for name in directories + files:
            value = Path(current) / name
            info = value.lstat()
            fact = {'mode': stat.S_IMODE(info.st_mode), 'uid': info.st_uid,
                    'gid': info.st_gid, 'mtimeNs': info.st_mtime_ns,
                    'flags':getattr(info, 'st_flags', 0),
                    'xattrs':xattrs(value)}
            if stat.S_ISLNK(info.st_mode):
                require(value.resolve().is_relative_to(root) and value.resolve().exists(),
                        'Bundle symlink must resolve inside retained products')
                fact.update(type='link', target=os.readlink(value))
            elif stat.S_ISDIR(info.st_mode):
                fact.update(type='directory')
            else:
                require(stat.S_ISREG(info.st_mode), 'No special bundle objects')
                fact.update(type='file', bytes=info.st_size, sha256=file_sha(value))
            result[value.relative_to(root).as_posix()] = fact
    return result


def validate_spec(spec):
    """Caller enumerates the build closure; additions in declared roots invalidate reuse."""
    require(type(spec) is dict and set(spec) == {'version', 'inputs', 'sourceRoots', 'settings', 'tools'}
            and type(spec['version']) is int and spec['version'] == 1 and
            type(spec['inputs']) is dict and spec['inputs'] and
            type(spec['sourceRoots']) is dict and spec['sourceRoots'] and
            type(spec['settings']) is dict and spec['settings'] and
            type(spec['tools']) is dict and spec['tools'], 'Complete explicit build specification')
    for name, expected in spec['inputs'].items():
        require(file_sha(name) == expected, 'Build input changed: ' + name)
    for name, expected_names in spec['sourceRoots'].items():
        root = path(name)
        require(root.is_dir() and type(expected_names) is list and
                expected_names == sorted(set(expected_names)), 'Exact source-root file membership')
        actual = []
        for current, directories, files in os.walk(root, followlinks=False):
            require(not any((Path(current) / item).is_symlink() for item in directories + files),
                    'Declare actual source roots without symlink traversal')
            actual.extend((Path(current) / item).relative_to(root).as_posix() for item in files)
        require(sorted(actual) == expected_names, 'Build source membership changed: ' + name)
        require(all(str(root / item) in spec['inputs'] for item in actual), 'All source members must be hashed inputs')
    for name, tool in spec['tools'].items():
        require(type(name) is str and type(tool) is dict and
                set(tool) == {'executable', 'versionProof'} and
                all(value in spec['inputs'] for value in tool.values()),
                'Actual tool executable and retained version-proof bytes in input closure')
    return digest(canonical(spec))


class BuildCache:
    def __init__(self, root):
        self.root = path(root)
        self.root.mkdir(parents=True, exist_ok=True)

    def publish(self, spec, products, provenance):
        key = validate_spec(spec)
        require(type(provenance) is dict and provenance and all(
            file_sha(name) == expected for name, expected in provenance.items()),
            'Retained original build/verification provenance required')
        products = path(products)
        facts = inventory(products)
        require(any(v['type'] == 'file' for v in facts.values()), 'Actual nonempty built products')
        require(validate_spec(spec) == key and inventory(products) == facts, 'Stable inputs and products')
        record = {'version': 1, 'specSHA256': key, 'spec': spec,
                  'products': str(products), 'inventory': facts, 'provenance': provenance}
        target = self.root / (key + '.json')
        publish(target, canonical(record) + b'\n')
        return {'record': str(target), 'recordSHA256': file_sha(target),
                'products': str(products), 'specSHA256': key}

    def lookup(self, spec):
        key = validate_spec(spec)
        target = self.root / (key + '.json')
        if not target.exists():
            return None
        with regular(target) as stream:
            record = strict(stream.read(32 * 1024**2 + 1))
        require(set(record) == {'version', 'specSHA256', 'spec', 'products', 'inventory', 'provenance'} and
                type(record['version']) is int and record['version'] == 1 and
                record['spec'] == spec and record['specSHA256'] == key and
                inventory(record['products']) == record['inventory'], 'Whole retained build identity')
        require(record['provenance'] and all(file_sha(name) == expected for
                name, expected in record['provenance'].items()), 'Original build provenance remains present')
        validate_spec(spec)
        return {'products': record['products'], 'record': str(target),
                'recordSHA256': file_sha(target), 'specSHA256': key, 'reused': True}


class ScratchJob:
    """Only a new owned scratch directory can be cleaned; failures retain it.

    Keep originals/backups/raw observations OUTSIDE this directory. Admission
    and the lease apply before command launch, not after partial evidence exists.
    """
    def __init__(self, store, parent, estimated_new_bytes):
        self.store, self.parent, self.estimate = store, path(parent), estimated_new_bytes
        self.succeeded = False

    def __enter__(self):
        self.parent.mkdir(parents=True, exist_ok=True)
        self.lock = self.store.writer()
        self.lock.__enter__()
        try:
            self.admission = admission(self.parent, self.estimate, build=True)
            require(self.parent.stat().st_dev == self.store.root.stat().st_dev,
                    'One admitted build volume for store and scratch')
            self.directory = Path(tempfile.mkdtemp(prefix='owned-build-', dir=self.parent))
            self.owner = identity(self.directory.stat())[:2]
            return self
        except BaseException:
            self.lock.__exit__(None, None, None)
            raise

    def finalize(self, receipts):
        require(type(receipts) is dict and receipts, 'Retained output receipts required before cleanup')
        for name, expected in receipts.items():
            require(not path(name).is_relative_to(self.directory), 'Retained receipts must be outside scratch')
            require(file_sha(name) == expected, 'Actual retained receipt hash')
            with regular(name) as stream:
                record = strict(stream.read(32 * 1024**2 + 1))
            if record.get('kind') == 'original-byte-stream':
                self.store.verify(name, expected)
            else:
                require(set(record) == {'version', 'specSHA256', 'spec', 'products', 'inventory', 'provenance'} and
                        type(record['version']) is int and record['version'] == 1,
                        'Verified storage or build receipt required')
                require(not path(record['products']).is_relative_to(self.directory) and
                        all(not path(item).is_relative_to(self.directory)
                            for item in list(record['spec']['inputs']) + list(record['provenance'])),
                        'Build references survive scratch cleanup')
                require(validate_spec(record['spec']) == record['specSHA256'] and
                        inventory(record['products']) == record['inventory'], 'Full retained build before cleanup')
                require(record['provenance'] and all(file_sha(item) == expected for
                        item, expected in record['provenance'].items()), 'Retained build provenance before cleanup')
        self.receipts = receipts.copy()
        self.succeeded = True

    def __exit__(self, kind, value, traceback):
        try:
            if kind is None and self.succeeded:
                require(not self.directory.is_symlink() and
                        identity(self.directory.stat())[:2] == self.owner, 'Only original owned scratch')
                for name, expected in self.receipts.items():
                    require(file_sha(name) == expected, 'Receipt remained stable before scratch cleanup')
                shutil.rmtree(self.directory)
        finally:
            self.lock.__exit__(kind, value, traceback)


def verified_copy(source, destination, *, follow_symlinks=True):
    """copy2-compatible verified APFS clone, bounded full-copy fallback elsewhere.

    New destinations only. Never clone mutable device data in place. This is for
    build staging/retained product copies, not changing any original evidence.
    """
    source = Path(source).resolve(strict=True) if follow_symlinks else path(source)
    destination = path(destination)
    require(not destination.exists() and not destination.is_symlink(), 'New copy destination only')
    expected = file_sha(source)
    destination.parent.mkdir(parents=True, exist_ok=True)
    with regular(source) as original:
        original_identity = identity(os.fstat(original.fileno()))
        temporary = destination.parent / ('.clone-' + uuid.uuid4().hex)
        try:
            cloned = False
            if os.uname().sysname == 'Darwin':
                result = subprocess.run(['/bin/cp', '-c', '-p', str(source), str(temporary)],
                                        capture_output=True, timeout=120)
                cloned = result.returncode == 0
                if not cloned and temporary.exists():
                    temporary.unlink()
            if not cloned:
                admission(destination.parent, original_identity[2])
                with temporary.open('xb') as output:
                    shutil.copyfileobj(original, output, 1024**2)
                shutil.copystat(source, temporary)
            require(file_sha(temporary) == expected and
                    original_identity == identity(os.fstat(original.fileno())), 'Copied exact stable source')
            os.link(temporary, destination, follow_symlinks=False)
            return str(destination)
        finally:
            if temporary.exists():
                temporary.unlink()


def clone_tree(source, destination, **kwargs):
    require('copy_function' not in kwargs, 'Use the verified copy function')
    return shutil.copytree(source, destination, copy_function=verified_copy, **kwargs)


def retain_bytes(store, body, destination):
    """Keep large command/APK bytes once, with readable independent COW views."""
    require(type(body) is bytes, 'Exact captured bytes required')
    key = digest(body)
    destination = path(destination)
    require(not destination.exists() and not destination.is_symlink(), 'Never overwrite retained command evidence')
    pool = store.root / 'materialized'
    pool.mkdir(exist_ok=True, mode=0o700)
    canonical_file = pool / key
    with store.writer():
        if canonical_file.exists() or canonical_file.is_symlink():
            require(file_sha(canonical_file) == key, 'Immutable retained byte pool')
        else:
            admission(pool, len(body))
            publish(canonical_file, body)
        verified_copy(canonical_file, destination)
    return key


def materialize_regular(archive, member, destination, canonical_files, canonical_directory=None):
    """Hash a TAR body before allocating a second physical copy of it."""
    require(member.isfile() and not member.issym() and not member.islnk(), 'Regular TAR body only')
    with archive.extractfile(member) as source:
        import hashlib
        key = hashlib.file_digest(source, 'sha256').hexdigest()
    destination = path(destination)
    require(not destination.exists() and not destination.is_symlink(), 'New extracted destination only')
    if canonical_directory is not None:
        directory = path(canonical_directory)
        directory.mkdir(parents=True, exist_ok=True, mode=0o700)
        canonical_file = directory / key
        if canonical_file.exists() or canonical_file.is_symlink():
            require(file_sha(canonical_file) == key, 'Immutable shared body identity')
        else:
            admission(directory, member.size)
            fd, temporary = tempfile.mkstemp(prefix='.materialize-', dir=directory)
            try:
                with os.fdopen(fd, 'wb') as output, archive.extractfile(member) as source:
                    shutil.copyfileobj(source, output, 1024**2)
                    output.flush()
                    os.fsync(output.fileno())
                require(file_sha(temporary) == key, 'New shared body identity')
                try: os.link(temporary, canonical_file, follow_symlinks=False)
                except FileExistsError:
                    require(file_sha(canonical_file) == key, 'Concurrent identical shared body')
            finally:
                os.unlink(temporary)
        verified_copy(canonical_file, destination)
        canonical_files[key] = canonical_file
        return key
    if member.size >= 1024**2 and key in canonical_files:
        verified_copy(canonical_files[key], destination)
    else:
        admission(destination.parent, member.size)
        with archive.extractfile(member) as source, destination.open('xb') as output:
            shutil.copyfileobj(source, output, 1024**2)
        require(file_sha(destination) == key, 'Exact extracted body')
        canonical_files.setdefault(key, destination)
    return key


class DeadlineInput:
    def __init__(self, stream, timeout):
        self.fd = stream.fileno()
        self.start = time.monotonic()
        self.wall = time.time()
        self.deadline = self.start + timeout

    def read(self, count):
        if count == 0: return b''
        remaining = self.deadline - time.monotonic()
        require(remaining > 0 and abs((time.time()-self.wall) - (time.monotonic()-self.start)) < 2,
                'Bounded capture deadline and stable clock')
        ready, _, _ = select.select([self.fd], [], [], remaining)
        require(ready, 'Capture command read timeout')
        return os.read(self.fd, count)


def capture_command_tar(store, command, record, stderr_log, *, maximum_bytes, timeout=300, writer=None):
    """Bounded own-child capture, explicit exit status, failed-prefix preservation."""
    record, stderr_log = path(record), path(stderr_log)
    running = Path(str(record)+'.running.json')
    terminal = Path(str(record)+'.command.json')
    require(not any(p.exists() or p.is_symlink() for p in (record, stderr_log, running, terminal)),
            'New capture command only')
    require(type(maximum_bytes) is int and maximum_bytes >= 0 and
            type(timeout) in (int,float) and 0 < timeout < float('inf') and
            isinstance(command,(tuple,list)) and command, 'Bounded explicit capture command')
    capture_options = {}
    if writer is not None:
        admission(store.root, 40 * 1024**2, reserve=store.writer_reserve(writer))
        capture_options['writer'] = writer
    else:
        admission(store.root, 40 * 1024**2)
    started = time.time_ns()
    error = None
    code = None
    with stderr_log.open('xb') as log:
        process = subprocess.Popen(list(map(str, command)), stdout=subprocess.PIPE, stderr=log,
                                   start_new_session=True)
        try:
            publish(running, canonical({'pid':process.pid, 'argv':list(map(str,command)),
                                        'startedNs':started}) + b'\n')
            reader = DeadlineInput(process.stdout, timeout)
            store.capture_tar(reader, record, maximum_bytes=maximum_bytes, **capture_options)
            code = process.wait(timeout=max(0.001, reader.deadline-time.monotonic()))
            require(code == 0, 'Capture command failed; raw bytes and stderr retained')
        except BaseException as exception:
            error = type(exception).__name__ + ': ' + str(exception)
            raise
        finally:
            if process.poll() is None:
                os.killpg(process.pid, signal.SIGTERM)
                try: process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGKILL)
                    process.wait()
            code = process.returncode
            process.stdout.close()
            result = {'argv':list(map(str,command)), 'pid':process.pid, 'exitCode':code,
                      'startedNs':started, 'finishedNs':time.time_ns(), 'error':error,
                      'record':str(record), 'store':str(store.root), 'stderrSHA256':file_sha(stderr_log)}
            if record.exists(): result['recordSHA256'] = file_sha(record)
            publish(terminal, canonical(result) + b'\n')
    return result
