#!/usr/bin/env python3
"""kit-hash.py KIT_DIR [--check]

Writes KIT_DIR/KIT.sha256 ("HASH  ./path" per line, sorted by path; the form `sha256sum -c` reads) over every regular file
of a test kit, and prints the list's own sha256. With --check, recomputes the list and fails (exit 1) on a changed, missing
or unlisted file, without writing anything.

Left out of the list: KIT.sha256 itself, dot files and dot directories, runtime state (runs*/ and prefixes*/ directories,
__pycache__/, *.current, *.lock) and symlinks. Pure Python: no child process carries a file name.
Unit test: tests/tooling/test_kit_hash.py.
"""
import hashlib
import os
import sys

SKIP_DIRS = {'runs', 'runs-t2', 'runs-h', 'prefixes', 'prefixes-void', '__pycache__'}
LIST = 'KIT.sha256'


def sha(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as handle:
        for block in iter(lambda: handle.read(1 << 20), b''):
            digest.update(block)
    return digest.hexdigest()


def listing(kit):
    rows = []
    for directory, dirs, files in os.walk(kit):
        dirs[:] = sorted(name for name in dirs if name not in SKIP_DIRS and not name.startswith('.'))
        for name in sorted(files):
            path = os.path.join(directory, name)
            rel = os.path.relpath(path, kit)
            if (os.path.islink(path) or rel == LIST or name.startswith('.')
                    or name.endswith('.current') or name.endswith('.lock')):
                continue
            rows.append((rel, f'{sha(path)}  ./{rel}\n'))
    rows.sort(key=lambda row: row[0])
    return ''.join(line for _, line in rows)


def main(argv):
    if len(argv) not in (1, 2) or (len(argv) == 2 and argv[1] != '--check') or not os.path.isdir(argv[0]):
        print(__doc__.strip().splitlines()[0].replace('kit-hash.py', 'usage: kit-hash.py'), file=sys.stderr)
        return 2
    kit = os.path.realpath(argv[0])
    body = listing(kit)
    target = os.path.join(kit, LIST)
    if len(argv) == 2:
        if os.path.islink(target) or not os.path.isfile(target):
            print(f'{LIST} is missing or not a regular file', file=sys.stderr)
            return 1
        with open(target, encoding='utf-8') as handle:
            recorded = handle.read()
        if recorded != body:
            old, new = set(recorded.splitlines()), set(body.splitlines())
            for line in sorted(old - new, key=lambda l: l[66:]):
                print(f'recorded, now differs or missing: {line[66:]}', file=sys.stderr)
            for line in sorted(new - old, key=lambda l: l[66:]):
                print(f'present, not as recorded: {line[66:]}', file=sys.stderr)
            return 1
        print(f'{LIST}: {body.count(chr(10))} files match')
        return 0
    if os.path.islink(target):
        print(f'refusing symlinked {LIST}', file=sys.stderr)
        return 1
    with open(target, 'w', encoding='utf-8') as handle:
        handle.write(body)
    print(f'{LIST}: {body.count(chr(10))} files; list sha256 {hashlib.sha256(body.encode()).hexdigest()}')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
