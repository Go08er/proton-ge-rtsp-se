#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-3-Clause
"""Compare a prepared Wine tree with the exact file list of a patch series.

The list has three kinds of rows, separated by tabs:
  series PATH SHA256  a file the series adds or changes, in its finished state
  other PATH          anything else in the folder of a listed file (a folder ends in /)
  generated PATH      a name the prepare step may leave in such a folder

The check fails when a listed file differs or is missing, when a folder holds a
name that is not listed or misses one that is, and when the files the patches
touch are not exactly the listed ones. It reads only.
"""
import argparse
import hashlib
import os
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys


class ListError(ValueError):
    pass


def checked_path(name):
    bare = name[:-1] if name.endswith('/') else name
    path = PurePosixPath(bare)
    if not bare or path.is_absolute() or str(path) != bare or '..' in path.parts \
            or re.search(r'[^A-Za-z0-9_./+~\-]', bare):
        raise ListError(f'unsafe path: {name!r}')
    return name


def series_paths(series, patch_root):
    """The paths all patches of the series touch, as Git reads the patches."""
    patches = []
    for line in series.read_text().splitlines():
        entry = line.strip()
        if not entry or entry.startswith('#'):
            continue
        patch = patch_root / checked_path(entry)
        if not patch.is_file():
            raise ListError(f'missing patch: {entry}')
        patches.append(str(patch.resolve()))
    if not patches:
        raise ListError('empty patch series')
    result = subprocess.run(['git', 'apply', '--numstat', '-z', *patches], text=True, capture_output=True, timeout=60)
    if result.returncode:
        raise ListError(f'invalid patch: {result.stderr.strip()}')
    paths = set()
    for record in result.stdout.split('\0'):
        if not record:
            continue
        fields = record.split('\t')
        if len(fields) != 3 or not fields[2]:
            raise ListError('renames are not supported in a listed series')
        paths.add(checked_path(fields[2]))
    return paths


def read_list(path):
    listed, other, generated, seen = {}, set(), set(), set()
    for number, line in enumerate(path.read_text().splitlines(), 1):
        if not line or line.startswith('#'):
            continue
        fields = line.split('\t')
        if fields[0] == 'series' and len(fields) == 3 and re.fullmatch('[0-9a-f]{64}', fields[2]):
            listed[checked_path(fields[1])] = fields[2]
        elif fields[0] == 'other' and len(fields) == 2:
            other.add(checked_path(fields[1]))
        elif fields[0] == 'generated' and len(fields) == 2:
            generated.add(checked_path(fields[1]))
        else:
            raise ListError(f'line {number} is not a valid row')
        if fields[1] in seen:
            raise ListError(f'line {number} repeats {fields[1]}')
        seen.add(fields[1])
    if not listed:
        raise ListError('the list names no file of the series')
    return listed, other, generated


def folder_names(tree, folders):
    """Everything directly in the given folders. A folder's name ends in /."""
    names = set()
    for folder in sorted(folders):
        path = tree / folder
        if path.is_symlink() or not path.is_dir():
            raise ListError(f'missing folder: {folder}')
        with os.scandir(path) as entries:
            for entry in entries:
                names.add(f'{folder}/{entry.name}' + ('/' if entry.is_dir(follow_symlinks=False) else ''))
    return names


def file_hash(path):
    if path.is_symlink() or not path.is_file():
        return None
    return hashlib.sha256(path.read_bytes()).hexdigest()


def folders_of(paths):
    return {str(PurePosixPath(path).parent) for path in paths}


def compare(tree, series, patch_root, list_file):
    listed, other, generated = read_list(list_file)
    touched = series_paths(series, patch_root)
    problems = [f'the series touches a file that is not listed: {path}' for path in sorted(touched - set(listed))]
    problems += [f'listed, but the series does not touch it: {path}' for path in sorted(set(listed) - touched)]
    present = folder_names(tree, folders_of(listed))
    expected = set(listed) | other
    problems += [f'extra file: {path}' for path in sorted(present - expected - generated)]
    problems += [f'missing file: {path}' for path in sorted(expected - present)]
    for path in sorted(set(listed) & present):
        if file_hash(tree / path) != listed[path]:
            problems.append(f'changed file: {path}')
    return problems, len(listed), len(other)


def write_list(tree, series, patch_root, list_file, generated):
    touched = series_paths(series, patch_root)
    rows = []
    for path in sorted(touched):
        digest = file_hash(tree / path)
        if digest is None:
            raise ListError(f'the tree has no regular file {path}')
        rows.append(f'series\t{path}\t{digest}')
    rest = folder_names(tree, folders_of(touched)) - touched - set(generated)
    rows += [f'other\t{checked_path(path)}' for path in sorted(rest)]
    rows += [f'generated\t{checked_path(path)}' for path in sorted(generated)]
    header = ('# The Wine files of one patch series in the finished, prepared tree.\n'
              '# Read by scripts/check-wine-file-list.py, which explains the rows.\n')
    list_file.write_text(header + '\n'.join(rows) + '\n')
    return len(touched), len(rest)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--wine-tree', type=Path, required=True)
    parser.add_argument('--series', type=Path, required=True)
    parser.add_argument('--patch-root', type=Path, required=True)
    parser.add_argument('--list', type=Path, required=True)
    parser.add_argument('--write', action='store_true', help='write the list from this tree instead of comparing')
    parser.add_argument('--generated', action='append', default=[], metavar='PATH',
                        help='with --write: a name the prepare step may leave')
    args = parser.parse_args()
    try:
        if args.write:
            count, rest = write_list(args.wine_tree, args.series, args.patch_root, args.list, args.generated)
            print(f'Wine file list written: {count} files of the series, {rest} other names')
            return 0
        problems, count, rest = compare(args.wine_tree, args.series, args.patch_root, args.list)
    except (ListError, OSError, UnicodeError, subprocess.SubprocessError) as error:
        print(f'ERROR: Wine file list: {error}', file=sys.stderr)
        return 1
    for problem in problems:
        print(f'ERROR: Wine file list: {problem}', file=sys.stderr)
    if problems:
        return 1
    print(f'Wine file list: {count} files of the series equal, {rest} other names complete')
    return 0


if __name__ == '__main__':
    sys.exit(main())
