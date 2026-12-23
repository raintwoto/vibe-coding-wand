"""No network, no launches, and no changes to the user's installed app."""
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from mac import update


class UpdateTests(unittest.TestCase):
    def setUp(self):
        self.release = dict(tag_name='v1.10.0', draft=False, prerelease=False,
                            assets=[dict(name=update.ASSET, digest='sha256:'+'0'*64)])

    def test_numeric(self):
        self.assertEqual(update.candidate(self.release,'1.9.9')[0], 'v1.10.0')
        for version in ['1.10.0','1.11.0','2.0.0']:
            self.assertIsNone(update.candidate(self.release,version))

    def test_invalid(self):
        for override in [dict(prerelease=True),dict(draft=True),dict(tag_name='v2.0.0-beta'),
                         dict(assets=[]),dict(assets=[dict(name=update.ASSET)])]:
            with self.assertRaises(RuntimeError):
                update.candidate(self.release | override, '1.3.6')

    def test_wrong_digest_never_mounts(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(update,'fetch') as fetch, patch.object(update,'run') as run:
            fetch.side_effect = lambda url, flag, dest: dest.write_bytes(b'bad')
            with self.assertRaisesRegex(RuntimeError,'校验失败'):
                update.prepare(Path(tmp), *update.candidate(self.release,'1.3.6'))
            run.assert_not_called()

    def test_swap_and_rollback(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(update,'verify') as verify:
            old, new = [Path(tmp)/s for s in ['old', 'new']]
            for d in [old,new]:
                d.mkdir()
                (d/'id').write_text(d.name)
            def fail(path):
                raise RuntimeError('launch')
            with self.assertRaisesRegex(RuntimeError,'launch'):
                update.replace(old,new,fail)
            self.assertEqual((old/'id').read_text(),'old')
            verify.side_effect = RuntimeError('invalid')
            with self.assertRaisesRegex(RuntimeError,'invalid'):
                update.replace(old,new,fail)
            self.assertEqual((old/'id').read_text(),'old')
            verify.side_effect = None
            update.replace(old,new,lambda p:self.assertEqual((p/'id').read_text(),'new'))
            self.assertEqual((new/'id').read_text(),'old')


if __name__ == '__main__':
    unittest.main()
