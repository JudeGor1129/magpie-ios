"""Verify the deployment target of both device executables inside an IPA."""
import argparse
import plistlib
import struct
from pathlib import Path
from zipfile import ZipFile


MINIMUM_IOS = '15.0'
MINIMUM_MACHO = 15 << 16


def check_deployment(archive: ZipFile, path: str, info: dict) -> None:
  if info.get('MinimumOSVersion') != MINIMUM_IOS:
    raise ValueError(f'{path}: expected MinimumOSVersion {MINIMUM_IOS}, got {info.get("MinimumOSVersion")}')
  with archive.open(path) as binary:
    header = binary.read(32)
    if len(header) != 32:
      raise ValueError(f'{path}: truncated Mach-O header')
    magic, cpu, _, _, count, size = struct.unpack_from('<6I', header)
    if magic != 0xfeedfacf or cpu != 0x0100000c or size > 4 << 20:
      raise ValueError(f'{path}: expected a thin arm64 Mach-O')
    commands = binary.read(size)
  if len(commands) != size:
    raise ValueError(f'{path}: truncated Mach-O load commands')
  offset = 0
  targets = []
  for _ in range(count):
    if offset + 8 > size:
      raise ValueError(f'{path}: invalid Mach-O load command count')
    cmd, length = struct.unpack_from('<II', commands, offset)
    if length < 8 or offset + length > size:
      raise ValueError(f'{path}: malformed Mach-O load command')
    if cmd == 0x32:  # LC_BUILD_VERSION
      if length < 24:
        raise ValueError(f'{path}: truncated LC_BUILD_VERSION')
      targets.append(struct.unpack_from('<II', commands, offset + 8))
    offset += length
  if offset != size or targets != [(2, MINIMUM_MACHO)]:  # PLATFORM_IOS, not simulator
    raise ValueError(f'{path}: expected iOS {MINIMUM_IOS} device target in LC_BUILD_VERSION, got {targets}')


def check_bundle(archive: ZipFile, bundle: str) -> None:
  info = plistlib.loads(archive.read(f'{bundle}/Info.plist'))
  check_deployment(archive, f'{bundle}/{info["CFBundleExecutable"]}', info)


def main() -> None:
  parser = argparse.ArgumentParser(description=__doc__)
  parser.add_argument('ipa', type=Path)
  args = parser.parse_args()
  with ZipFile(args.ipa) as archive:
    app = 'Payload/Magpie.app'
    check_bundle(archive, app)
    check_bundle(archive, app + '/PlugIns/MagpieShare.appex')
  print(f'Verified iOS {MINIMUM_IOS} device deployment for app and Share Extension')


if __name__ == '__main__':
  main()
