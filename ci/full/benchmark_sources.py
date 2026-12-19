from pathlib import Path
import subprocess

REQUIRED_PATHS = ('Native', 'MagpieApp', 'MagpieShare', 'Tests', 'project-full.yml', 'CoreBridge', 'UPSTREAM_SHA')


def archive_sources(repository: Path, revision: str, output: Path) -> None:
  paths = list(REQUIRED_PATHS)
  # The pinned baseline predates Compatibility; never inject HEAD sources.
  compatibility = subprocess.check_output(
    ['git', 'ls-tree', '-z', '--name-only', revision, '--', 'Compatibility'],
    cwd=repository,
  )
  if compatibility:
    paths.append('Compatibility')
  subprocess.run(
    ['git', 'archive', '--output', str(output), revision, '--', *paths],
    cwd=repository, check=True,
  )
