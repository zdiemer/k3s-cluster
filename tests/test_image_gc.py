"""join-cluster.sh writes the image-GC drop-in as KubeletConfiguration, not a flag."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]


class ImageGcDropInTests(unittest.TestCase):
    def test_drop_in_is_kubelet_configuration_not_a_flag(self):
        # --image-maximum-gc-age is not a kubelet flag: as a kubelet-arg it
        # stopped k3s-agent from starting on the 2026-12-25 canary.
        for name in ('join-cluster.sh',):
            text = (ROOT / name).read_text()
            self.assertNotIn('--kubelet-arg=image-maximum-gc-age', text)
            self.assertNotIn('"image-maximum-gc-age=', text)
        join = (ROOT / 'join-cluster.sh').read_text()
        body = re.search(r"<< 'IMGGCEOF'\n(.*?)\nIMGGCEOF", join, re.S).group(1)
        self.assertIn('kind: KubeletConfiguration', body)
        self.assertIn('imageMaximumGCAge: 168h', body)
        self.assertIn('agent/etc/kubelet.conf.d/50-image-gc.conf', join)


if __name__ == '__main__':
    unittest.main()
