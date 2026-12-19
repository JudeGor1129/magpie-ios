from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest
from benchmark_sources import REQUIRED_PATHS, archive_sources


class BenchmarkSourceTests(unittest.TestCase):
  def setUp(self):
    self.temp = tempfile.TemporaryDirectory()
    self.addCleanup(self.temp.cleanup)
    self.root = Path(self.temp.name)
    self.repo = self.root / 'repo'
    self.repo.mkdir()
    self.git('init', '-q')
    for name in REQUIRED_PATHS:
      path = self.repo / name
      if name in ('project-full.yml', 'UPSTREAM_SHA'):
        path.write_text('baseline\n')
      else:
        path.mkdir()
        (path / 'input.txt').write_text('baseline\n')
    self.commit()
    self.baseline = self.git('rev-parse', 'HEAD').strip()
    compatibility = self.repo / 'Compatibility'
    compatibility.mkdir()
    (compatibility / 'MagpieCompatibility.swift').write_text('// candidate\n')
    self.commit()

  def git(self, *args):
    return subprocess.check_output(['git', '-C', str(self.repo), *args], text=True)

  def commit(self):
    self.git('add', '.')
    self.git('-c', 'user.name=Benchmark Test', '-c', 'user.email=test@example.invalid', 'commit', '-qm', 'fixture')

  def snapshot(self, revision):
    output = self.root / 'source.tar'
    archive_sources(self.repo, revision, output)
    with tarfile.open(output) as archive:
      return set(archive.getnames())

  def test_candidate_contains_compatibility_and_all_required_sources(self):
    names = self.snapshot('HEAD')
    self.assertIn('Compatibility/MagpieCompatibility.swift', names)
    self.assertTrue(set(REQUIRED_PATHS).issubset(names))

  def test_baseline_without_compatibility_does_not_copy_candidate_sources(self):
    names = self.snapshot(self.baseline)
    self.assertTrue(set(REQUIRED_PATHS).issubset(names))
    self.assertFalse(any(name.startswith('Compatibility') for name in names))

  def test_missing_required_source_still_fails(self):
    self.git('rm', '-rq', 'Native')
    self.commit()
    with self.assertRaises(subprocess.CalledProcessError):
      self.snapshot('HEAD')


if __name__ == '__main__':
  unittest.main()
