"""Exercise the join script's kernel baseline without changing the test host."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'join-cluster.sh'


class JoinSecurityTests(unittest.TestCase):
    def run_baseline(self, current, fail=False):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        (root / 'etc/sysctl.d').mkdir(parents=True)
        bindir = root / 'bin'
        bindir.mkdir()
        mock = bindir / 'sysctl'
        mock.write_text('#!/bin/bash\nif [[ "$1" == -n ]]; then echo "$TEST_MAP_COUNT"; else exit 0; fi\n')
        mock.chmod(0o755)
        apply = bindir / 'systemd-sysctl'
        apply.write_text('#!/bin/bash\nprintf "%s\\n" "$@" > "$TEST_LOG"\nexit "$TEST_EXIT"\n')
        apply.chmod(0o755)
        source = SCRIPT.read_text().split('# --- Kernel tuning ---', 1)[1].split('# --- File descriptor', 1)[0]
        source = source.replace('/etc/', str(root / 'etc') + '/').replace('/usr/lib/systemd/systemd-sysctl', str(apply))
        env = dict(os.environ, PATH=str(bindir) + ':' + os.environ['PATH'], TEST_MAP_COUNT=str(current), TEST_LOG=str(root / 'apply.log'), TEST_EXIT='1' if fail else '0')
        result = subprocess.run(['bash', '-c', 'ZRAM_ENABLED=false\n' + source], env=env, capture_output=True, text=True)
        return root, result

    def test_preserves_large_map_count_and_network_requirements(self):
        root, result = self.run_baseline(1048576)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('vm.max_map_count=1048576', (root / 'etc/sysctl.d/99-k3s-node.conf').read_text())
        security = (root / 'etc/sysctl.d/99-z-k3s-security.conf').read_text()
        for key in ['net.ipv4.conf.*.accept_redirects=0', 'net.ipv4.conf.*.send_redirects=0', 'net.ipv6.conf.*.accept_redirects=0', 'fs.suid_dumpable=0']:
            self.assertIn(key, security)
        for key in ['ip_forward=', 'rp_filter=', 'accept_ra=']:
            self.assertNotIn(key, security)
        self.assertEqual((root / 'apply.log').read_text().strip(), str(root / 'etc/sysctl.d/99-z-k3s-security.conf'))
        self.assertIn('ProcessSizeMax=0', (root / 'etc/systemd/coredump.conf.d/90-k3s-no-host-coredumps.conf').read_text())

    def test_raises_map_count_to_elasticsearch_floor(self):
        root, result = self.run_baseline(65530)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('vm.max_map_count=262144', (root / 'etc/sysctl.d/99-k3s-node.conf').read_text())

    def test_failed_security_application_stops_enrollment(self):
        root, result = self.run_baseline(262144, fail=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((root / 'etc/systemd/coredump.conf.d').exists())

    def test_invalid_map_count_stops_enrollment(self):
        root, result = self.run_baseline('invalid')
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((root / 'etc/sysctl.d/99-k3s-node.conf').exists())


if __name__ == '__main__':
    unittest.main()
