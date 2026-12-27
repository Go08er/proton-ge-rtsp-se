#!/usr/bin/env python3
"""Write the identity.json that fresh_setup.py needs, from a prepared source and its generated copy.

It says which source the receipt is for: pin, series digest, SDK image, the hashes of the prepared Wine tree and of the
copy, and each file that differs between them. A difference outside GE's generated files is refused.
"""
import argparse
import json
import os
from pathlib import Path
import sys

from fresh_setup import source_bridge, source_digest


def value(path, key, separator):
    rows = [line.split(separator, 1)[1] for line in path.read_text().splitlines() if line.startswith(key + separator)]
    if len(rows) != 1:
        raise ValueError(f'{path}: expected one {key}, found {len(rows)}')
    return rows[0]


def identity(prepared, compiled, state, pin):
    env = {k: v for k, v in os.environ.items() if k not in ('TAR_OPTIONS', 'POSIXLY_CORRECT')}
    env['LC_ALL'] = 'C'
    pin_id = value(pin, 'PIN_ID', '=')
    if value(state, 'pin_id', '\t') != pin_id:
        raise ValueError('the source was prepared for another pin')
    return dict(pin_id=pin_id, series_digest=value(state, 'patch_series_digest', '\t'),
                steamrt_image_id=value(pin, 'PIN_STEAMRT_IMAGE_ID', '='),
                generated_source_changes=source_bridge(prepared, compiled),
                source_hash=source_digest(prepared, env), compiled_source_hash=source_digest(compiled, env),
                compiled_source_path=str(compiled))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--prepared-source', required=True, type=Path, help='the prepared Wine tree, SOURCE/wine')
    parser.add_argument('--compiled-source', required=True, type=Path, help='the copy with GE\'s generated files, src-wine')
    parser.add_argument('--state', required=True, type=Path, help='prepared-source.tsv of the state directory')
    parser.add_argument('--pin', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    args = parser.parse_args()
    try:
        prepared, compiled = args.prepared_source.resolve(strict=True), args.compiled_source.resolve(strict=True)
        if prepared == compiled:
            raise ValueError('the copy must not be the prepared tree itself')
        data = identity(prepared, compiled, args.state, args.pin)
        with args.output.open('x') as stream:
            stream.write(json.dumps(data, indent=2) + '\n')
    except (OSError, ValueError) as error:
        print(f'ERROR: {error}', file=sys.stderr)
        return 1
    print(f'{args.output}: {len(data["generated_source_changes"])} generated files differ from the prepared source')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
