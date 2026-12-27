#!/usr/bin/env python3
"""Make the src-wine that fresh_setup.py compiles: the prepared Wine tree with the files that GE's build generates.

GE's own copy can't be used as it is. GE runs autoreconf in it, which leaves other caches and backup files than the prepared
tree has. So this copies the prepared tree and writes the contents of GE's 14 generated files over it. The modes of files that
the prepared tree already has are kept.

Before that it compares GE's copy with the prepared tree. Each difference outside the 14 files is printed. A known leftover of
autoreconf is left out; anything else ends the run, because then the build would compile a source that the receipt doesn't cover.
"""
import argparse
from pathlib import Path
import shutil
import subprocess
import sys

from fresh_setup import GENERATED_PATHS, inventory_tree, source_bridge

# Left behind by autoreconf, read by no compile step.
CACHE = 'autom4te.cache'
BACKUPS = ('configure~', 'include/config.h.in~')
# autoreconf writes this one again. Its contents are compiled, so only its mode may differ.
TEMPLATE = 'include/config.h.in'


def left_out(prepared, built):
    """The differences outside the generated files, as {name: reason}. Raises ValueError if one of them isn't known."""
    result, unknown = {}, []
    for name in sorted(prepared.keys() | built.keys()):
        before, after = prepared.get(name), built.get(name)
        if before == after or name in GENERATED_PATHS:
            continue
        if name == CACHE or name.startswith(CACHE + '/'):
            result[CACHE + '/'] = "autoconf's cache"
        elif name in BACKUPS:
            result[name] = 'backup file of autoreconf'
        elif name == TEMPLATE and before and after and before[0] == after[0] == 'file' and before[2] == after[2]:
            result[name] = f'same contents, mode {after[1]:o} instead of {before[1]:o}'
        else:
            unknown.append(name)
    if unknown:
        more = f' and {len(unknown) - 10} more' if len(unknown) > 10 else ''
        raise ValueError("GE's copy of Wine differs from the prepared source in: " + ', '.join(unknown[:10]) + more)
    return result


def make_copy(prepared, built, output):
    before, after = inventory_tree(prepared), inventory_tree(built)
    skipped = left_out(before, after)
    for name in sorted(GENERATED_PATHS):
        if after.get(name, ('absent',))[0] != 'file' or before.get(name, ('file',))[0] != 'file':
            raise ValueError("GE's copy of Wine lacks a generated file: " + name)
        if name in before and before[name][1] != after[name][1]:
            skipped[name] = f'contents taken, mode {before[name][1]:o} kept instead of {after[name][1]:o}'
    output.mkdir()
    children = sorted(str(path) for path in prepared.iterdir() if path.name != '.git')
    subprocess.run(['cp', '-a', '--reflink=auto', '--', *children, str(output)], check=True)
    shutil.copystat(prepared, output)
    for name in sorted(GENERATED_PATHS):
        # Writing into an existing file keeps its mode.
        shutil.copyfile(built / name, output / name)
        if name not in before:
            shutil.copymode(built / name, output / name)
    source_bridge(prepared, output)
    return skipped


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--prepared-source', required=True, type=Path, help='the prepared Wine tree, SOURCE/wine')
    parser.add_argument('--build-copy', required=True, type=Path, help="GE's copy of it in a build directory, src-wine")
    parser.add_argument('--output', required=True, type=Path, help='the directory to make')
    args = parser.parse_args()
    try:
        prepared, built = args.prepared_source.resolve(strict=True), args.build_copy.resolve(strict=True)
        if prepared == built:
            raise ValueError("GE's copy must not be the prepared tree itself")
        if args.output.exists() or args.output.is_symlink():
            raise ValueError(f'{args.output} exists already')
        skipped = make_copy(prepared, built, args.output)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f'ERROR: {error}', file=sys.stderr)
        return 1
    print(f"{args.output}: the prepared source with {len(GENERATED_PATHS)} files that GE's build generates")
    for name, reason in skipped.items():
        print(f"Not as in the build's copy: {name} ({reason})")
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
