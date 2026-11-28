#!/usr/bin/env python3
"""Keep a release archive's dSYMs so a device report can be symbolised later.

The app sends MetricKit diagnostics whose frames carry only a binary UUID and an
offset into the binary's __TEXT segment, and each release archives into a
temporary workspace that is removed after the run. The dSYM went with it, so
no arrived report could ever be read back to a function: BUS-464 stayed open for
two weeks on reports nobody could symbolise, and the Mac Catalyst build's
SIGTRAP reports (26 through 2026-11-28) had the same problem.

Usage:
  keep-dsym.py <archive.xcarchive> --platform ios|mac --build <build number> [--dest <dir>]

Copies every *.dSYM in the archive under <dest>/dSYM/<path inside the archive>,
writes <dest>/index.json with, per architecture, the binary's UUID and its
__TEXT vmaddr, and merges with an index already there (same UUID and arch is
replaced). A frame is then
  atos -o <dest>/dSYM/<dSYM>/Contents/Resources/DWARF/<name> -arch <arch> \
       -l <textVMAddress> <textVMAddress + offsetIntoBinaryTextSegment>

Exit 0 when at least one binary is indexed, 1 when none could be (the caller
warns and carries on: a missing dSYM must not fail a release), 2 on bad usage.
"""
import argparse
import json
import re
import shutil
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

UUID_LINE = re.compile(r'^UUID:\s*([0-9A-Fa-f-]{36})\s*\(([^)]+)\)')
SEGMENT = re.compile(r'^\s*segname\s+(\S+)$')
VMADDR = re.compile(r'^\s*vmaddr\s+(0x[0-9A-Fa-f]+)$')


def parse_uuids(text):
    """[(uuid, arch)] from `dwarfdump --uuid`."""
    out = []
    for line in text.splitlines():
        m = UUID_LINE.match(line.strip())
        if m:
            out.append((m.group(1).upper(), m.group(2)))
    return out


def parse_text_vmaddr(text):
    """__TEXT vmaddr from one image's `otool -l` output, or None."""
    name = None
    for line in text.splitlines():
        m = SEGMENT.match(line)
        if m:
            name = m.group(1)
            continue
        m = VMADDR.match(line)
        if m and name == '__TEXT':
            return m.group(1)
    return None


def find_dsyms(archive):
    """{relative path: dSYM path} for every bundle in the archive."""
    archive = Path(archive)
    return {str(p.relative_to(archive)): p for p in sorted(archive.rglob('*.dSYM')) if p.is_dir()}


def dwarf_binary(dsym):
    """The DWARF file inside a dSYM, which carries the UUID and load commands."""
    dwarf_dir = Path(dsym) / 'Contents' / 'Resources' / 'DWARF'
    if not dwarf_dir.is_dir():
        return None
    for candidate in sorted(dwarf_dir.iterdir()):
        if candidate.is_file():
            return candidate
    return None


def run(*argv):
    try:
        r = subprocess.run(argv, capture_output=True, text=True, timeout=120)
    except (OSError, subprocess.SubprocessError) as e:
        return None, str(e)
    if r.returncode != 0:
        return None, (r.stderr or r.stdout).strip()[:200]
    return r.stdout, ''


def describe(dwarf):
    """[(uuid, arch, text vmaddr)] for one DWARF file; [] when it cannot be read."""
    text, error = run('dwarfdump', '--uuid', str(dwarf))
    if text is None:
        return [], f'dwarfdump --uuid {dwarf.name}: {error}'
    rows = []
    for uuid, arch in parse_uuids(text):
        loads, error = run('otool', '-arch', arch, '-l', str(dwarf))
        vmaddr = parse_text_vmaddr(loads) if loads is not None else None
        rows.append({'uuid': uuid, 'arch': arch, 'textVMAddress': vmaddr})
    return rows, ''


def keep(archive, platform, build, dest):
    """Copy the archive's dSYMs into dest and return the merged index."""
    archive = Path(archive).resolve()
    dest = Path(dest).resolve()
    kept, skipped, binaries = [], [], []
    for relpath, dsym in find_dsyms(archive).items():
        dwarf = dwarf_binary(dsym)
        if dwarf is None:
            skipped.append(f'{relpath}: no DWARF file')
            continue
        rows, error = describe(dwarf)
        if not rows:
            skipped.append(f'{relpath}: {error or "no UUID"}')
            continue
        target = dest / 'dSYM' / relpath
        if target.exists():
            shutil.rmtree(target)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copytree(dsym, target, symlinks=True)
        kept.append(relpath)
        for row in rows:
            binaries.append({'name': dwarf.name, 'dSYM': str(Path('dSYM') / relpath), **row})
    index_path = dest / 'index.json'
    previous = []
    if index_path.is_file():
        try:
            previous = json.loads(index_path.read_text(encoding='utf-8')).get('binaries') or []
        except (OSError, ValueError):
            previous = []
    fresh = {(b.get('uuid'), b.get('arch')) for b in binaries}
    merged = binaries + [b for b in previous if (b.get('uuid'), b.get('arch')) not in fresh]
    merged.sort(key=lambda b: (b.get('name') or '', b.get('arch') or ''))
    index = {'platform': platform, 'build': build,
             'keptAt': datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
             'archive': archive.name, 'binaries': merged}
    if binaries:
        dest.mkdir(parents=True, exist_ok=True)
        index_path.write_text(json.dumps(index, indent=1, ensure_ascii=False) + '\n', encoding='utf-8')
    return {'kept': kept, 'skipped': skipped, 'binaries': binaries, 'index': str(index_path),
            'dest': str(dest)}


def main(argv=None):
    p = argparse.ArgumentParser(prog='keep-dsym', description=__doc__.split('\n')[0])
    p.add_argument('archive')
    p.add_argument('--platform', required=True, choices=('ios', 'mac'))
    p.add_argument('--build', required=True)
    p.add_argument('--dest', help='default: <repo>/build/laa/<platform>/<build>')
    a = p.parse_args(argv)
    if not re.fullmatch(r'[0-9][0-9.]*', a.build):
        print('error: --build must be the build number', file=sys.stderr)
        return 2
    archive = Path(a.archive)
    if not archive.is_dir():
        print(f'error: no archive at {archive}', file=sys.stderr)
        return 2
    dest = Path(a.dest) if a.dest else Path(__file__).resolve().parents[2] / 'build' / 'laa' / a.platform / a.build
    result = keep(archive, a.platform, a.build, dest)
    for line in result['skipped']:
        print(f'skipped {line}', file=sys.stderr)
    if not result['binaries']:
        print(f'error: no dSYM to keep from {archive.name}', file=sys.stderr)
        return 1
    print(f'kept {len(result["kept"])} dSYMs, {len(result["binaries"])} binaries in {result["dest"]}')
    print(f'index: {result["index"]}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
