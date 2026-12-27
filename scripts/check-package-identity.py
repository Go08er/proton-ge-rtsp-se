#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-3-Clause
"""Check that a built package is the one its pin describes, file by file.

  check-package-identity.py PACKAGE_DIR --pin FILE [--series FILE] [--state DIR] [--forbid LIST]
  check-package-identity.py PACKAGE_DIR --write-list [--state DIR]

The check fails unless
  - version, compatibilitytool.vdf and RTSP-GE-BUILD.txt carry the pin's names, commits and series,
  - every file has the hash the build recorded in RTSP-GE-FILES.tsv, with none missing and none extra,
  - with --state, the description and that list are the ones of this state directory,
  - with --forbid, no file of the list is in the package.

The build writes RTSP-GE-FILES.tsv with --write-list as its last step before packing, and with --state a copy into the state
directory. Its rows, separated by tabs, are "file SHA256 PATH" and "link TARGET PATH".
A forbid list has a path and a sha256 on each line, in either order. Only a file with that path and that hash is refused.
Check a package before its first start: Proton adds files to it. The check reads only.
"""
import argparse
import hashlib
import os
from pathlib import Path, PurePosixPath
import re
import stat
import sys

DESCRIPTION = 'RTSP-GE-BUILD.txt'
FILES = 'RTSP-GE-FILES.tsv'
STATE_FILES = 'package-files.tsv'
STATE_RECORD = 'prepared-source.tsv'
SHA256 = re.compile(r'[0-9a-f]{64}')

# A line of the description and the pin key with its value.
PIN_LINES = (
    ('Pin', 'PIN_ID'),
    ('Build name', 'PIN_BUILD_NAME'),
    ('GE source label', 'PIN_SOURCE_VERSION'),
    ('GE commit', 'PIN_SOURCE_COMMIT'),
    ('GE tree', 'PIN_SOURCE_TREE'),
    ('Wine commit', 'PIN_WINE_COMMIT'),
    ('FFmpeg commit', 'PIN_FFMPEG_COMMIT'),
)
SERIES_LINE = 'Wine patch-series SHA-256'
# A line of the description and the field of the state directory's record with its value.
STATE_LINES = (
    (SERIES_LINE, 'patch_series_digest'),
    ('Prepared source-state SHA-256', 'root_repo_state_sha256'),
    ('Wine patched source-state SHA-256', 'wine_repo_state_sha256'),
    ('FFmpeg patched source-state SHA-256', 'ffmpeg_repo_state_sha256'),
)


class PackageError(ValueError):
    pass


def sha256(path):
    with open(path, 'rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def checked_path(name):
    path = PurePosixPath(name)
    if not name or path.is_absolute() or str(path) != name or '..' in path.parts or re.search(r'[\x00-\x1f]', name):
        raise PackageError(f'unsafe path: {name!r}')
    return name


def read_text(path):
    if path.is_symlink() or not path.is_file():
        raise PackageError(f'missing or not a regular file: {path.name}')
    return path.read_text(encoding='utf-8')


def raise_error(error):
    raise error


def package_files(package):
    """Every file and link of the package except the list itself, as {path: (kind, hash or target)}."""
    found = {}
    for folder, folders, names in os.walk(package, onerror=raise_error):
        links = [name for name in folders if os.path.islink(os.path.join(folder, name))]
        for name in names + links:
            path = os.path.join(folder, name)
            relative = checked_path(os.path.relpath(path, package))
            if relative == FILES:
                continue
            mode = os.lstat(path).st_mode
            if stat.S_ISLNK(mode):
                target = os.readlink(path)
                if re.search(r'[\x00-\x1f]', target):
                    raise PackageError(f'unsafe link target: {relative}')
                found[relative] = ('link', target)
            elif stat.S_ISREG(mode):
                found[relative] = ('file', sha256(path))
            else:
                raise PackageError(f'neither a file nor a link: {relative}')
    if not found:
        raise PackageError('the package is empty')
    return found


def list_text(found):
    return ''.join(f'{kind}\t{value}\t{path}\n' for path, (kind, value) in sorted(found.items()))


def read_list(text):
    recorded = {}
    for number, line in enumerate(text.splitlines(), 1):
        fields = line.split('\t')
        if len(fields) != 3 or fields[0] not in ('file', 'link') or not fields[1] \
                or fields[0] == 'file' and not SHA256.fullmatch(fields[1]):
            raise PackageError(f'{FILES} line {number} is not valid')
        if checked_path(fields[2]) in recorded:
            raise PackageError(f'{FILES} names a file twice: {fields[2]}')
        recorded[fields[2]] = (fields[0], fields[1])
    if not recorded:
        raise PackageError(f'{FILES} is empty')
    return recorded


def read_pin(path):
    """The plain KEY=value lines of a pin."""
    values = {}
    for line in read_text(path).splitlines():
        if not line or line.startswith('#'):
            continue
        key, separator, value = line.partition('=')
        if not separator or not re.fullmatch(r'PIN_[A-Z0-9_]+', key) or key in values:
            raise PackageError(f'invalid pin line: {line[:60]!r}')
        values[key] = value
    return values


def pin_value(pin, key):
    if not pin.get(key):
        raise PackageError(f'the pin has no {key}')
    return pin[key]


def series_digest(series):
    """The digest the build scripts use: the series file, then each patch by name and hash."""
    lines = [f'series\t{sha256(series)}\n']
    for line in read_text(series).splitlines():
        entry = line.partition('#')[0].strip()
        if entry:
            patch = series.parent / checked_path(entry)
            if not patch.is_file():
                raise PackageError(f'missing patch: {entry}')
            lines.append(f'patch\t{entry}\t{sha256(patch)}\n')
    if len(lines) == 1:
        raise PackageError('the patch series is empty')
    return hashlib.sha256(''.join(lines).encode()).hexdigest()


def read_state(path):
    values = {}
    for line in read_text(path).splitlines():
        key, _, value = line.partition('\t')
        if key in values:
            raise PackageError(f'{path.name} has {key} twice')
        values[key] = value
    return values


def read_forbidden(path):
    entries = []
    for number, line in enumerate(read_text(path).splitlines(), 1):
        if not line.strip() or line.startswith('#'):
            continue
        match = re.fullmatch(r'(?P<a>[0-9a-f]{64})(?:\t| [ *])(?P<b>.+)|(?P<c>.+?)[ \t]+(?P<d>[0-9a-f]{64})', line)
        if not match:
            raise PackageError(f'{path.name} line {number} is not a path and a sha256')
        entries.append((checked_path(match['b'] or match['c']), match['a'] or match['d']))
    if not entries:
        raise PackageError(f'{path.name} forbids nothing')
    return entries


def description_value(lines, label):
    values = [line[len(label) + 2:] for line in lines if line.startswith(label + ': ')]
    if len(values) != 1:
        raise PackageError(f'{DESCRIPTION} has {len(values)} lines "{label}"')
    return values[0]


def name_errors(package, pin):
    """version and compatibilitytool.vdf give the pin's build name, and that name fits the pin's GE version and release."""
    errors = []
    name = pin_value(pin, 'PIN_BUILD_NAME')
    ge_version = re.search(r'\d+-\d+$', pin_value(pin, 'PIN_SOURCE_VERSION'))
    release = re.search(r'se\d+-p\d+$', pin_value(pin, 'PIN_ID'))
    for part in (ge_version, release):
        if part and not re.search(rf'(?<!\d){re.escape(part[0])}(?!\d)', name):
            errors.append(f'the build name {name} does not say {part[0]}')
    version = read_text(package / 'version')
    if not re.fullmatch(rf'\d+ {re.escape(name)}\n', version):
        errors.append(f'version says {version.strip()!r}, not {name}')
    tool = read_text(package / 'compatibilitytool.vdf')
    if re.findall(r'"display_name"\s+"([^"]*)"', tool) != [name]:
        errors.append(f'compatibilitytool.vdf does not name {name} once')
    return errors


def description_errors(package, pin_path, pin, series, state):
    errors = []
    lines = read_text(package / DESCRIPTION).splitlines()
    wanted = [(label, pin_value(pin, key), 'the pin') for label, key in PIN_LINES]
    wanted.append(('Pin file SHA-256', sha256(pin_path), 'the pin'))
    wanted.append((SERIES_LINE, series_digest(series), 'the patch series'))
    # Pins before schema 5 have no FFmpeg patches of their own and no such line.
    state_lines = [line for line in STATE_LINES if line[1] != 'ffmpeg_repo_state_sha256' or pin.get('PIN_SCHEMA_VERSION') == '5']
    if state is not None:
        record = read_state(state / STATE_RECORD)
        for label, key in state_lines:
            if not SHA256.fullmatch(record.get(key, '')):
                raise PackageError(f'{STATE_RECORD} has no {key}')
            wanted.append((label, record[key], 'the state directory'))
    for label, _ in state_lines:
        if not SHA256.fullmatch(description_value(lines, label)):
            errors.append(f'{DESCRIPTION}: "{label}" is not a sha256')
    for label, value, source in wanted:
        found = description_value(lines, label)
        if found != value:
            errors.append(f'{DESCRIPTION}: "{label}" is {found}, {source} says {value}')
    return errors


def file_errors(package, found, state):
    errors = []
    text = read_text(package / FILES)
    if state is not None and read_text(state / STATE_FILES) != text:
        errors.append(f'{FILES} is not the list this state directory holds')
    recorded = read_list(text)
    for path in sorted(recorded.keys() - found.keys()):
        errors.append(f'missing file: {path}')
    for path in sorted(found.keys() - recorded.keys()):
        errors.append(f'extra file: {path}')
    for path in sorted(found.keys() & recorded.keys()):
        if found[path] != recorded[path]:
            errors.append(f'changed file: {path}')
    return errors


def forbidden_errors(package, found, entries):
    errors = []
    for path, digest in entries:
        kind, value = found.get(path, (None, None))
        # A link, or a file behind a linked folder, which the list of files doesn't show under this path.
        if kind != 'file':
            target = os.path.realpath(package / path)
            value = sha256(target) if os.path.isfile(target) else None
        if value == digest:
            errors.append(f'forbidden file: {path}')
    return errors


def write_list(package, state):
    text = list_text(package_files(package))
    targets = [package / FILES] + ([state / STATE_FILES] if state is not None else [])
    for target in targets:
        if target.is_symlink():
            raise PackageError(f'refusing to write through a link: {target.name}')
        target.write_text(text, encoding='utf-8')
        target.chmod(0o644)
    print(f'Package file list written: {text.count(chr(10))} files and links')


def check(package, args, state):
    pin_path = args.pin.resolve(strict=True)
    pin = read_pin(pin_path)
    series = args.series or pin_path.parent.parent / 'patches' / f'series-{pin_value(pin, "PIN_ID")}-release'
    found = package_files(package)
    errors = name_errors(package, pin)
    errors += description_errors(package, pin_path, pin, series, state)
    errors += file_errors(package, found, state)
    if args.forbid:
        errors += forbidden_errors(package, found, read_forbidden(args.forbid))
    for error in errors[:20]:
        print(f'ERROR: {error}', file=sys.stderr)
    if len(errors) > 20:
        print(f'ERROR: and {len(errors) - 20} more', file=sys.stderr)
    if errors:
        return 1
    print(f'Package is {pin["PIN_BUILD_NAME"]}: {len(found)} files and links as the build recorded them')
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('package', type=Path)
    parser.add_argument('--pin', type=Path, help='the pin the package was built from')
    parser.add_argument('--series', type=Path, help='its patch series (default: patches/series-PIN_ID-release beside config/)')
    parser.add_argument('--state', type=Path, help='the state directory of the build')
    parser.add_argument('--forbid', type=Path, help='a list of files that must not be in the package')
    parser.add_argument('--write-list', action='store_true', help='record the files of a finished package instead of checking')
    args = parser.parse_args()
    if args.write_list == bool(args.pin) or args.write_list and (args.forbid or args.series):
        parser.error('give either --pin or --write-list')
    try:
        package = args.package.resolve(strict=True)
        state = args.state.resolve(strict=True) if args.state else None
        if not package.is_dir():
            raise PackageError('the package is not a directory')
        if args.write_list:
            write_list(package, state)
            return 0
        return check(package, args, state)
    except (PackageError, OSError, UnicodeError) as error:
        print(f'ERROR: {error}', file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main())
