"""Regression coverage for scripts/laa/keep-dsym.py."""

import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from _util import load_module

keep = load_module('keep_dsym', 'laa/keep-dsym.py')

DWARF_UUID = ('UUID: 11111111-2222-3333-4444-555555555555 (arm64) '
              '/tmp/LAA.app.dSYM/Contents/Resources/DWARF/LAA\n'
              'UUID: 66666666-7777-8888-9999-AAAAAAAAAAAA (x86_64) '
              '/tmp/LAA.app.dSYM/Contents/Resources/DWARF/LAA\n')
OTOOL = """
Load command 0
      cmd LC_SEGMENT_64
  segname __PAGEZERO
   vmaddr 0x0000000000000000
Load command 1
      cmd LC_SEGMENT_64
  segname __TEXT
   vmaddr 0x0000000100000000
   vmsize 0x0000000000010000
Load command 2
      cmd LC_SEGMENT_64
  segname __DATA
   vmaddr 0x0000000100010000
"""


class ParseTests(unittest.TestCase):
    def test_uuids_keep_every_architecture(self):
        self.assertEqual(keep.parse_uuids(DWARF_UUID),
                         [('11111111-2222-3333-4444-555555555555', 'arm64'),
                          ('66666666-7777-8888-9999-AAAAAAAAAAAA', 'x86_64')])

    def test_uuids_ignore_other_lines(self):
        self.assertEqual(keep.parse_uuids('warning: no debug information\n'), [])

    def test_text_vmaddr_is_the_text_segment(self):
        self.assertEqual(keep.parse_text_vmaddr(OTOOL), '0x0000000100000000')

    def test_text_vmaddr_needs_the_text_segment(self):
        self.assertIsNone(keep.parse_text_vmaddr('segname __DATA\n vmaddr 0x100\n'))
        self.assertIsNone(keep.parse_text_vmaddr(''))


@unittest.skipUnless(sys.platform == 'darwin' and shutil.which('clang') and shutil.which('dsymutil'),
                     'needs macOS clang and dsymutil')
class KeepTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.archive = self.root / 'run' / 'LAA.xcarchive'
        dsym_dir = self.archive / 'dSYMs'
        dsym_dir.mkdir(parents=True)
        source = self.root / 'main.c'
        source.write_text('int main(void) { return 0; }\n', encoding='utf-8')
        self.binary = self.root / 'LAA'
        self.assertEqual(subprocess.run(['clang', '-g', '-o', str(self.binary), str(source)],
                                        capture_output=True).returncode, 0)
        made = subprocess.run(['dsymutil', str(self.binary), '-o', str(dsym_dir / 'LAA.app.dSYM')],
                              capture_output=True, text=True)
        if made.returncode != 0 or not (dsym_dir / 'LAA.app.dSYM').is_dir():
            self.skipTest(f'dsymutil could not make a dSYM: {made.stderr.strip()[:200]}')
        uuid = subprocess.run(['dwarfdump', '--uuid', str(self.binary)], capture_output=True, text=True)
        self.uuid = [line.split()[1] for line in uuid.stdout.splitlines() if line.startswith('UUID:')][0]

    def tearDown(self):
        self.tmp.cleanup()

    def test_keeps_the_dsym_and_indexes_its_uuid_and_text_address(self):
        dest = self.root / 'build' / 'ios' / '2611290001'
        result = keep.keep(self.archive, 'ios', '2611290001', dest)
        self.assertEqual(result['skipped'], [])
        self.assertTrue((dest / 'dSYM' / 'dSYMs' / 'LAA.app.dSYM' / 'Contents' / 'Resources' / 'DWARF' / 'LAA').is_file())
        index = json.loads((dest / 'index.json').read_text(encoding='utf-8'))
        self.assertEqual((index['platform'], index['build'], index['archive']), ('ios', '2611290001', 'LAA.xcarchive'))
        rows = {(row['uuid'], row['arch']): row for row in index['binaries']}
        row = rows[(self.uuid, 'arm64')]
        self.assertEqual(row['name'], 'LAA')
        self.assertEqual(row['dSYM'], 'dSYM/dSYMs/LAA.app.dSYM')
        self.assertEqual(row['textVMAddress'], '0x0000000100000000')

    def test_a_second_run_keeps_what_the_first_indexed(self):
        dest = self.root / 'build' / 'ios' / '2611290001'
        keep.keep(self.archive, 'ios', '2611290001', dest)
        index_path = dest / 'index.json'
        index = json.loads(index_path.read_text(encoding='utf-8'))
        index['binaries'].append({'name': 'Bridge', 'dSYM': 'dSYM/Bridge.dSYM', 'uuid': 'A' * 8,
                                  'arch': 'arm64', 'textVMAddress': '0x0'})
        index_path.write_text(json.dumps(index), encoding='utf-8')
        keep.keep(self.archive, 'ios', '2611290001', dest)
        names = [row['name'] for row in json.loads(index_path.read_text(encoding='utf-8'))['binaries']]
        self.assertEqual(sorted(names), ['Bridge', 'LAA'])

    def test_a_universal_dsym_indexes_every_architecture(self):
        universal = self.root / 'universal.xcarchive' / 'dSYMs'
        universal.mkdir(parents=True)
        fat = self.root / 'fat'
        made = subprocess.run(['clang', '-g', '-arch', 'arm64', '-arch', 'x86_64',
                               '-o', str(fat), str(self.root / 'main.c')], capture_output=True, text=True)
        if made.returncode != 0:
            self.skipTest(f'clang could not build a universal probe: {made.stderr.strip()[:200]}')
        dSYM = universal / 'LAA.app.dSYM'
        if subprocess.run(['dsymutil', str(fat), '-o', str(dSYM)], capture_output=True).returncode != 0:
            self.skipTest('dsymutil could not make a universal dSYM')
        archs = subprocess.run(['lipo', '-archs', str(fat)], capture_output=True, text=True).stdout.split()
        result = keep.keep(universal.parent, 'mac', '2611290002', self.root / 'out')
        self.assertEqual(sorted(row['arch'] for row in result['binaries']), sorted(archs))
        for row in result['binaries']:
            self.assertRegex(row['uuid'], r'^[0-9A-F]{8}-')
            self.assertEqual(int(row['textVMAddress'], 16), 0x100000000, row)

    def test_an_archive_without_a_dsym_indexes_nothing(self):
        empty = self.root / 'empty.xcarchive'
        empty.mkdir()
        result = keep.keep(empty, 'ios', '2611290001', self.root / 'out')
        self.assertEqual((result['kept'], result['binaries']), ([], []))
        self.assertFalse((self.root / 'out' / 'index.json').exists())


if __name__ == '__main__':
    unittest.main()
