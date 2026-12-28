#!/usr/bin/env python3
"""Exercise framework checkout checks using only temporary local repositories."""
import os
import runpy
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[1] / 'scripts'
verify = runpy.run_path(str(SCRIPTS / "test-platform.py"))["verify_framework_checkout"]


def git(root, *args):
    return subprocess.check_output(
        ['git', '-C', str(root), '-c', 'user.name=Fixture', '-c', 'user.email=fixture',
         '-c', 'commit.gpgSign=false', *args], text=True, timeout=15).strip()


class FrameworkCheckout(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix='framework checkout ')
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        git(self.root, 'init', '-q')
        git(self.root, 'commit', '--allow-empty', '-qm', 'flat framework')

    def check(self, root):
        return verify(root, git(root, 'rev-parse', 'HEAD'))

    def add_unit(self):
        unit = self.root / 'nilcompiler'
        git(self.root, 'init', '-q', 'nilcompiler')
        git(unit, 'commit', '--allow-empty', '-qm', 'pinned compiler')
        (self.root / '.gitmodules').write_text(
            '[submodule "compiler"]\n\tpath = nilcompiler\n\turl = compiler\n', encoding='utf-8')
        git(self.root, 'add', '.gitmodules')
        git(self.root, 'update-index', '--add', '--cacheinfo', '160000', git(unit, 'rev-parse', 'HEAD'), 'nilcompiler')
        git(self.root, 'commit', '-qm', 'split framework')
        git(self.root, 'submodule', 'init', '--quiet')
        return unit

    def test_flat(self):
        self.assertEqual(self.check(self.root), 0)

    def test_wrong_parent(self):
        with self.assertRaisesRegex(AssertionError, 'pinned revision'):
            verify(self.root, '0' * 40)

    def test_tracked_edits(self):
        self.add_unit()
        with (self.root / '.gitmodules').open('a', encoding='utf-8') as handle:
            handle.write('# changed\n')
        with self.assertRaisesRegex(AssertionError, 'local changes'):
            self.check(self.root)

    def test_pinned(self):
        self.add_unit()
        self.assertEqual(self.check(self.root), 1)

    def test_uninitialized(self):
        self.add_unit()
        clone = self.root / 'consumer'
        git(self.root, 'clone', '-q', '--no-recurse-submodules', '.', 'consumer')
        self.assertEqual(git(clone, 'status', '--porcelain'), '')
        with self.assertRaisesRegex(AssertionError, 'git submodule update'):
            self.check(clone)

    def test_wrong_commit(self):
        unit = self.add_unit()
        git(unit, 'commit', '--allow-empty', '-qm', 'different compiler')
        with self.assertRaisesRegex(AssertionError, 'pinned commits'):
            self.check(self.root)


@unittest.skipUnless(os.name == 'posix', 'the development scripts use a POSIX shell')
class SDKDiscovery(unittest.TestCase):
    def test_explicit_preferred_and_legacy_roots(self):
        with tempfile.TemporaryDirectory(prefix='SDK check ') as tmp:
            root = Path(tmp)
            web = root / 'web'
            web.mkdir()

            def resolve(explicit=''):
                output = subprocess.check_output(
                    ['sh', '-c', '. "$1" && nilweb_sdk "$2"', 'sh', str(SCRIPTS / 'sdk.sh'), str(web)],
                    env=dict(os.environ, NIL_SDK=str(explicit)), text=True, timeout=10)
                return Path(output.strip()).resolve()

            legacy = root / 'exec-nil-framework/sdk'
            legacy.mkdir(parents=True)
            self.assertEqual(resolve(), legacy.resolve())
            preferred = root / 'exec-nilf/sdk'
            preferred.mkdir(parents=True)
            self.assertEqual(resolve(), preferred.resolve())
            override = root / 'explicit SDK'
            override.mkdir()
            self.assertEqual(resolve(override), override.resolve())


if __name__ == '__main__':
    unittest.main()
