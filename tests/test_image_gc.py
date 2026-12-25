"""join-cluster.sh and apply-updates.sh must write the same image-GC drop-in."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]


class ImageGcDropInTests(unittest.TestCase):
    def test_join_and_apply_write_identical_drop_in(self):
        join = (ROOT / 'join-cluster.sh').read_text()
        join_body = re.search(r"<< 'IMGGCEOF'\n(.*?)\nIMGGCEOF", join, re.S).group(1)
        apply = (ROOT / 'apply-updates.sh').read_text()
        apply_body = re.search(r"IMGGC_WANT='(.*?)'\n", apply, re.S).group(1)
        self.assertEqual(join_body, apply_body)

    def test_drop_in_appends_rather_than_replaces(self):
        # A bare `kubelet-arg:` in config.yaml.d would replace config.yaml's
        # list and silently drop container log rotation.
        join = (ROOT / 'join-cluster.sh').read_text()
        body = re.search(r"<< 'IMGGCEOF'\n(.*?)\nIMGGCEOF", join, re.S).group(1)
        self.assertIn('kubelet-arg+:', body)
        self.assertIn('"image-maximum-gc-age=168h"', body)


if __name__ == '__main__':
    unittest.main()
