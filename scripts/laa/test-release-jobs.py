import unittest
from unittest.mock import patch
from release_jobs import choose, parallelism


class ReleaseJobs(unittest.TestCase):
    def test_load(self):
        for swap, expected in ((20, 4), (64, 4), (65, 2), (74, 2), (75, 1), (85, 1)):
            self.assertEqual(parallelism(4, {'host': {'swapPct': swap}}), expected)
        self.assertEqual(parallelism(4, {'running': 1}), 2)
        self.assertEqual(parallelism(4, {'waiting': [{}]}), 1)
        self.assertEqual(parallelism(4, {'level': 'hard'}), 1)
        self.assertEqual(parallelism(2, {'host': {'swapPct': 20}}), 2)
        self.assertEqual(parallelism(4, {'limits': {'softSwapPct': 65}, 'host': {'swapPct': 61}}), 1)

    def test_no_engine(self):
        with patch('release_jobs.subprocess.check_output', side_effect=OSError):
            self.assertEqual(choose(4), 2)


if __name__ == '__main__':
    unittest.main()
