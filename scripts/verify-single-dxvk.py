#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-3-Clause
"""The three single-DXVK checks of a Proton tool directory against stock GE-Proton11-16 (SE4-P16 commit C).

SE4-P16 commit C repealed the dual-DXVK mode: SE4 ships GE-Proton11-16's single DXVK, built from GE-Proton11-16's pinned
DXVK commit, and GE's own launcher. The desktop's DXVK equality ruling (2026-12-06) defines "equal to stock":

  (1) dxvk       The DXVK set files/lib/wine/dxvk/ equals stock GE-Proton11-16's (that it is the only set is check (2)).
                 The file sets are equal (by
                 name per arch, no extra or missing file). Every DLL the DXVK build makes equals stock's byte for byte except
                 three PE build-stamp fields, located from each file's own headers:
                   - the COFF header's TimeDateStamp:       4 bytes at e_lfanew + 8 (e_lfanew is read at file offset 0x3c);
                   - the optional header's CheckSum:        4 bytes at e_lfanew + 24 + 64 (the same for PE32 and PE32+);
                   - the export directory's TimeDateStamp:  4 bytes at the file offset of data directory 0's RVA, plus 4.
                 Exactly these 12 bytes are masked (set to zero) and everything else is compared byte for byte, through the
                 sha256 of the masked file. The offsets computed from the file's own headers must equal stock's (the
                 headers agree). openvr_api_dxvk.dll (both arches) and the version file are compared unmasked. The version
                 file must name the stock DXVK commit. Any other difference fails.
  (2) no-legacy  No files/lib/wine/dxvk-legacy/ and no other dxvk-legacy path anywhere in the tool directory.
  (3) launcher   The launcher's DXVK selection equals stock's: `proton` is byte-identical to stock's `proton`, and in any
                 case it contains none of DXVK_LEGACY_DEFAULT_APPIDS, PROTON_DXVK_LEGACY, dxvklegacy.

The stock reference is the pin's PIN_STOCK_* keys (the in-build verify has no stock tree):
  --stock-proton-sha256  sha256 of stock's proton
  --stock-dxvk-commit    the DXVK commit stock's files/lib/wine/dxvk/version names
  --stock-dxvk-files     comma-separated rows, one per file of stock's files/lib/wine/dxvk/:
                           PATH:exact:SHA256
                           PATH:pe-stamps:COFF_TS_OFFSET:CHECKSUM_OFFSET:EXPORT_TS_OFFSET:MASKED_SHA256   (offsets 0x-hex)
A missing or malformed reference fails the check that needs it; no check passes vacuously.

  verify-single-dxvk.py --tool-dir DIR --stock-proton-sha256 HEX --stock-dxvk-commit HEX --stock-dxvk-files ROWS
  verify-single-dxvk.py --describe STOCK_TOOL_DIR      print the three PIN_STOCK_* lines of a stock tool directory

Exit 0 only if all three checks passed; 1 if any failed; 2 on a usage error. Reads files only; runs nothing.
"""
import argparse
import hashlib
import os
import re
import stat
import struct
import sys

DXVK_REL = 'files/lib/wine/dxvk'
ARCHES = ('i386-windows', 'x86_64-windows')
# The files the ruling compares unmasked: Valve's prebuilt openvr_api_dxvk.dll copies and the version file.
UNMASKED = ('openvr_api_dxvk.dll',)
LEGACY_TOKENS = (b'DXVK_LEGACY_DEFAULT_APPIDS', b'PROTON_DXVK_LEGACY', b'dxvklegacy')
LEGACY_PATH = re.compile(r'dxvk[-_]?legacy', re.I)
FIELD_NAMES = ('COFF header TimeDateStamp', 'optional header CheckSum', 'export directory TimeDateStamp')
SHA = re.compile(r'^[0-9a-f]{64}$')
OFF = re.compile(r'^0x[0-9a-f]+$')


class PEError(ValueError):
    pass


def u16(data, offset):
    if offset < 0 or offset + 2 > len(data):
        raise PEError('header read outside the file at 0x%x' % offset)
    return struct.unpack_from('<H', data, offset)[0]


def u32(data, offset):
    if offset < 0 or offset + 4 > len(data):
        raise PEError('header read outside the file at 0x%x' % offset)
    return struct.unpack_from('<I', data, offset)[0]


def stamp_fields(data):
    """The three PE build-stamp fields of DATA, from its own headers: [(name, offset, how)], in FIELD_NAMES order."""
    e_lfanew = u32(data, 0x3c)
    if data[e_lfanew:e_lfanew + 4] != b'PE\0\0':
        raise PEError('no PE signature at e_lfanew 0x%x' % e_lfanew)
    coff = e_lfanew + 4
    sections = u16(data, coff + 2)
    optional_size = u16(data, coff + 16)
    optional = e_lfanew + 24
    magic = u16(data, optional)
    if magic == 0x10b:
        rva_count_at, directories = optional + 92, optional + 96
    elif magic == 0x20b:
        rva_count_at, directories = optional + 108, optional + 112
    else:
        raise PEError('unknown optional header magic 0x%x' % magic)
    if u32(data, rva_count_at) < 1 or directories + 8 > optional + optional_size:
        raise PEError('no data directory 0 (export)')
    export_rva = u32(data, directories)
    if export_rva == 0:
        raise PEError('no export directory')
    table = optional + optional_size
    export_offset = None
    for index in range(sections):
        row = table + 40 * index
        virtual_size, virtual_address, raw_size, raw_pointer = (u32(data, row + 8), u32(data, row + 12),
                                                                u32(data, row + 16), u32(data, row + 20))
        if virtual_address <= export_rva < virtual_address + max(virtual_size, raw_size):
            if export_rva - virtual_address + 8 > raw_size:
                raise PEError('export directory is not backed by file data')
            export_offset = raw_pointer + (export_rva - virtual_address)
            break
    if export_offset is None:
        raise PEError('export directory RVA 0x%x lies in no section' % export_rva)
    fields = [(FIELD_NAMES[0], e_lfanew + 8, 'e_lfanew 0x%x + 8' % e_lfanew),
              (FIELD_NAMES[1], e_lfanew + 24 + 64, 'e_lfanew 0x%x + 24 + 64' % e_lfanew),
              (FIELD_NAMES[2], export_offset + 4, 'export directory at file offset 0x%x, + 4' % export_offset)]
    # The masked bytes may not overlap each other or the header bytes that locate them.
    locating = [(0x3c, 4), (e_lfanew, 4), (coff + 2, 2), (coff + 16, 2), (optional, 2), (rva_count_at, 4),
                (directories, 4), (table, 40 * sections)]
    spans = [(offset, 4) for _, offset, _ in fields]
    for i, (a, n) in enumerate(spans):
        if a + n > len(data):
            raise PEError('%s lies outside the file' % FIELD_NAMES[i])
        for b, m in spans[i + 1:] + locating:
            if a < b + m and b < a + n:
                raise PEError('%s overlaps another masked or locating field' % FIELD_NAMES[i])
    return fields


def masked_sha256(data, fields):
    masked = bytearray(data)
    for _, offset, _ in fields:
        masked[offset:offset + 4] = b'\0\0\0\0'
    return hashlib.sha256(bytes(masked)).hexdigest()


def parse_rows(text):
    """PIN_STOCK_DXVK_FILES -> {path: row}; raises ValueError on any malformed or incomplete reference."""
    rows = {}
    if not text:
        raise ValueError('empty')
    for entry in text.split(','):
        part = entry.split(':')
        path = part[0]
        if not re.fullmatch(r'(?:(?:i386|x86_64)-windows/)?[A-Za-z0-9_.-]+', path) or path in rows:
            raise ValueError('bad or repeated path in %r' % entry)
        if len(part) == 3 and part[1] == 'exact' and SHA.match(part[2]):
            rows[path] = ('exact', part[2])
        elif (len(part) == 6 and part[1] == 'pe-stamps' and all(OFF.match(p) for p in part[2:5])
              and SHA.match(part[5]) and path.endswith('.dll')):
            rows[path] = ('pe-stamps', tuple(int(p, 16) for p in part[2:5]), part[5])
        else:
            raise ValueError('malformed row %r' % entry)
    dlls = {p for p in rows if p.endswith('.dll')}
    if 'version' not in rows or rows['version'][0] != 'exact':
        raise ValueError('no exact version row')
    if any(p.rsplit('/', 1)[-1] in UNMASKED and rows[p][0] != 'exact' for p in dlls):
        raise ValueError('openvr_api_dxvk.dll must be compared unmasked')
    if any('/' not in p for p in dlls) or not any(rows[p][0] == 'pe-stamps' for p in dlls):
        raise ValueError('no DXVK DLL rows')
    return rows


def tree_entries(root):
    """Every path below ROOT (relative), as {path: kind} with kind file, dir or other; symlinks are 'other'."""
    out = {}
    for directory, dirs, files in os.walk(root):
        for name in dirs + files:
            full = os.path.join(directory, name)
            mode = os.lstat(full).st_mode
            kind = 'dir' if stat.S_ISDIR(mode) else 'file' if stat.S_ISREG(mode) else 'other'
            out[os.path.relpath(full, root)] = kind
        dirs[:] = [d for d in dirs if not os.path.islink(os.path.join(directory, d))]
    return out


def check_dxvk(tool, commit, rows_text, say):
    try:
        rows = parse_rows(rows_text)
    except ValueError as error:
        return say('FAIL: the stock DXVK reference (PIN_STOCK_DXVK_FILES) is missing or malformed: %s' % error)
    if not re.fullmatch(r'[0-9a-f]{40}', commit or ''):
        return say('FAIL: the stock DXVK commit (PIN_STOCK_DXVK_COMMIT) is missing or malformed')
    root = os.path.join(tool, DXVK_REL)
    if os.path.islink(root) or not os.path.isdir(root):
        return say('FAIL: %s/ is absent or a symlink' % DXVK_REL)
    ok = True
    # (1) judges files/lib/wine/dxvk/ alone; that no second (dxvk-legacy) set exists anywhere is check (2).
    found = tree_entries(root)
    want_files = set(rows)
    want_dirs = {p.rsplit('/', 1)[0] for p in rows if '/' in p}
    got_files = {p for p, k in found.items() if k == 'file'}
    got_dirs = {p for p, k in found.items() if k == 'dir'}
    for path in sorted(p for p, k in found.items() if k == 'other'):
        ok = say('FAIL: %s/%s is not a regular file or directory' % (DXVK_REL, path))
    for path in sorted(got_files - want_files):
        ok = say('FAIL: extra file %s/%s (not in stock GE-Proton11-16)' % (DXVK_REL, path))
    for path in sorted(want_files - got_files):
        ok = say('FAIL: missing file %s/%s (stock GE-Proton11-16 has it)' % (DXVK_REL, path))
    for path in sorted(got_dirs ^ want_dirs):
        ok = say('FAIL: directory set differs from stock: %s/%s' % (DXVK_REL, path))
    for path in sorted(want_files & got_files):
        data = open(os.path.join(root, path), 'rb').read()
        row = rows[path]
        if row[0] == 'exact':
            if hashlib.sha256(data).hexdigest() != row[1]:
                ok = say('FAIL: %s differs from stock (compared byte for byte)' % path)
            else:
                say('ok: %s is byte-identical to stock' % path)
            continue
        try:
            fields = stamp_fields(data)
        except PEError as error:
            ok = say('FAIL: %s: cannot locate the PE build-stamp fields: %s' % (path, error))
            continue
        offsets = tuple(offset for _, offset, _ in fields)
        if offsets != row[1]:
            ok = say('FAIL: %s: its headers place the build-stamp fields at %s, stock at %s (the headers differ)' % (
                path, ', '.join('0x%x' % o for o in offsets), ', '.join('0x%x' % o for o in row[1])))
            continue
        where = '; '.join('%s at 0x%x (%s)' % (name, offset, how) for name, offset, how in fields)
        if masked_sha256(data, fields) != row[2]:
            ok = say('FAIL: %s differs from stock outside the three PE build-stamp fields [masked: %s]' % (path, where))
        else:
            say('ok: %s equals stock except the three PE build-stamp fields [masked: %s]' % (path, where))
    version = os.path.join(root, 'version')
    if os.path.isfile(version) and not os.path.islink(version):
        text = open(version, 'rb').read().decode('utf-8', 'replace')
        named = re.fullmatch(r' ?([0-9a-f]{40}) dxvk \(([^()\n]*)\)\n', text)
        if not named or named.group(1) != commit:
            ok = say('FAIL: version does not name the stock DXVK commit %s: %r' % (commit, text[:120]))
        else:
            say('ok: version names DXVK %s (%s)' % (named.group(1), named.group(2)))
    return ok


def check_no_legacy(tool, say):
    hits = sorted(p for p in tree_entries(tool) if LEGACY_PATH.search(p))
    for path in hits[:20]:
        say('FAIL: dxvk-legacy path in the artifact: %s' % path)
    if len(hits) > 20:
        say('FAIL: ... and %d more dxvk-legacy paths' % (len(hits) - 20))
    if not hits:
        say('ok: no dxvk-legacy path anywhere in the tool directory')
    return not hits


def check_launcher(tool, proton_sha256, say):
    if not SHA.match(proton_sha256 or ''):
        return say('FAIL: the stock launcher reference (PIN_STOCK_PROTON_SHA256) is missing or malformed')
    path = os.path.join(tool, 'proton')
    if os.path.islink(path) or not os.path.isfile(path):
        return say('FAIL: proton is absent or not a regular file')
    data = open(path, 'rb').read()
    ok = True
    actual = hashlib.sha256(data).hexdigest()
    if actual != proton_sha256:
        ok = say('FAIL: proton (sha256 %s) is not stock GE-Proton11-16\'s proton (sha256 %s)' % (actual, proton_sha256))
    else:
        say('ok: proton is byte-identical to stock (sha256 %s)' % actual)
    for token in LEGACY_TOKENS:
        if token in data:
            ok = say('FAIL: proton contains the dual-DXVK token %s' % token.decode())
    if ok:
        say('ok: proton contains none of %s' % ', '.join(t.decode() for t in LEGACY_TOKENS))
    return ok


def describe(tool):
    """The PIN_STOCK_* lines of a stock tool directory (used once, to write the pin)."""
    root = os.path.join(tool, DXVK_REL)
    rows = []
    for path, kind in sorted(tree_entries(root).items()):
        if kind == 'dir':
            continue
        if kind != 'file':
            raise SystemExit('stock %s/%s is not a regular file' % (DXVK_REL, path))
        data = open(os.path.join(root, path), 'rb').read()
        if path.endswith('.dll') and path.rsplit('/', 1)[-1] not in UNMASKED:
            fields = stamp_fields(data)
            rows.append('%s:pe-stamps:%s:%s' % (path, ':'.join('0x%x' % o for _, o, _ in fields), masked_sha256(data, fields)))
        else:
            rows.append('%s:exact:%s' % (path, hashlib.sha256(data).hexdigest()))
    version = open(os.path.join(root, 'version'), encoding='utf-8').read()
    commit = re.fullmatch(r' ?([0-9a-f]{40}) dxvk \([^()\n]*\)\n', version).group(1)
    proton = hashlib.sha256(open(os.path.join(tool, 'proton'), 'rb').read()).hexdigest()
    parse_rows(','.join(rows))
    print('PIN_STOCK_PROTON_SHA256=%s' % proton)
    print('PIN_STOCK_DXVK_COMMIT=%s' % commit)
    print('PIN_STOCK_DXVK_FILES=%s' % ','.join(rows))


def main(argv):
    parser = argparse.ArgumentParser(add_help=True, description='SE4-P16 commit C: the three single-DXVK checks.')
    parser.add_argument('--tool-dir')
    parser.add_argument('--stock-proton-sha256', default='')
    parser.add_argument('--stock-dxvk-commit', default='')
    parser.add_argument('--stock-dxvk-files', default='')
    parser.add_argument('--describe', metavar='STOCK_TOOL_DIR')
    args = parser.parse_args(argv)
    if args.describe:
        describe(args.describe)
        return 0
    if not args.tool_dir or not os.path.isdir(args.tool_dir):
        parser.print_usage(sys.stderr)
        return 2
    print('single-DXVK checks of %s against stock GE-Proton11-16 (PE build-stamp fields: %s)' % (
        args.tool_dir, '; '.join(['COFF header TimeDateStamp at e_lfanew + 8',
                                  'optional header CheckSum at e_lfanew + 24 + 64',
                                  'export directory TimeDateStamp at the export directory\'s file offset + 4'])))
    results = []
    for number, name, run in (
            (1, 'dxvk', lambda say: check_dxvk(args.tool_dir, args.stock_dxvk_commit, args.stock_dxvk_files, say)),
            (2, 'no-legacy', lambda say: check_no_legacy(args.tool_dir, say)),
            (3, 'launcher', lambda say: check_launcher(args.tool_dir, args.stock_proton_sha256, say))):
        def say(message, prefix='  (%d) ' % number):
            print(prefix + message)
            return not message.startswith('FAIL')
        passed = bool(run(say))
        results.append(passed)
        print('check (%d) %s: %s' % (number, name, 'PASS' if passed else 'FAIL'))
    print('single-DXVK: %s' % ('PASS' if all(results) else 'FAIL'))
    return 0 if all(results) else 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
