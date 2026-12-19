import io
import plistlib
import struct
import unittest
from zipfile import ZipFile

from deployment import check_bundle, check_deployment


def executable(version=15 << 16, platform=2, cpu=0x0100000c):
  command = struct.pack('<IIIIII', 0x32, 24, platform, version, 26 << 16, 0)
  return struct.pack('<IIIIIIII', 0xfeedfacf, cpu, 0, 2, 1, len(command), 0, 0) + command


class DeploymentTests(unittest.TestCase):
  def test_requires_both_info_and_device_target(self):
    cases = [
      (executable(), '15.0', None),
      (executable(), '16.0', 'MinimumOSVersion'),
      (executable(version=16 << 16), '15.0', 'LC_BUILD_VERSION'),
      (executable(version=15 << 16 | 1 << 8), '15.0', 'LC_BUILD_VERSION'),
      (executable(platform=7), '15.0', 'LC_BUILD_VERSION'),
      (executable(cpu=0x01000007), '15.0', 'thin arm64'),
      (executable()[:-1], '15.0', 'truncated Mach-O load commands'),
      (b'not a binary', '15.0', 'truncated Mach-O header'),
    ]
    for binary, declared, error in cases:
      with self.subTest(error=error, binary=binary.hex(), declared=declared):
        with ZipFile(io.BytesIO(), 'w') as archive:
          archive.writestr('Magpie', binary)
          if error is None:
            check_deployment(archive, 'Magpie', {'MinimumOSVersion': declared})
          else:
            with self.assertRaisesRegex(ValueError, error):
              check_deployment(archive, 'Magpie', {'MinimumOSVersion': declared})

  def test_extension_is_validated_independently_of_the_app(self):
    app = 'Payload/Magpie.app'
    extension = app + '/PlugIns/MagpieShare.appex'
    with ZipFile(io.BytesIO(), 'w') as archive:
      for bundle, name, binary in [(app, 'Magpie', executable()), (extension, 'MagpieShare', executable(version=16 << 16))]:
        archive.writestr(bundle + '/Info.plist', plistlib.dumps({'CFBundleExecutable': name, 'MinimumOSVersion': '15.0'}))
        archive.writestr(bundle + '/' + name, binary)
      check_bundle(archive, app)
      with self.assertRaisesRegex(ValueError, 'MagpieShare.*LC_BUILD_VERSION'):
        check_bundle(archive, extension)


if __name__ == '__main__':
  unittest.main()
