"""Only the public metadata of synthetic apps is needed for negative cases."""
import unittest

from check_apk import APP, check_update, validate


INFO = f"""package: name='{APP}' versionCode='42' versionName='1.0'
minSdkVersion:'24'
targetSdkVersion:'37'
launchable-activity: name='{APP}.MainActivity'
"""
FILES = {"classes.dex", "lib/arm64-v8a/libapp.so", "lib/arm64-v8a/libflutter.so",
         "assets/flutter_assets/AssetManifest.bin"}
CERT = " certificate SHA-256 digest: "
SIGNER = "Signer #1" + CERT + "a" * 64


class CheckApkTest(unittest.TestCase):
    def test_accepts_both_build_tools_formats_without_trusting_source_stamps(self):
        old = validate(INFO.replace("minSdkVersion", "sdkVersion"), SIGNER, FILES)
        stamp = "Source Stamp Signer:" + CERT + "b" * 64
        for signer in ["V2 Signer:", "V3.0 Signer:", "V3.1 Signer: (minSdkVersion=33, maxSdkVersion=2147483647)"]:
            current = validate(INFO, signer + CERT + "a" * 64 + "\n" + stamp, FILES)
            check_update(current, old)
        with self.assertRaises(ValueError):
            validate(INFO, stamp, FILES)

    def test_incompatible_update(self):
        current = validate(INFO, SIGNER, FILES)
        with self.assertRaisesRegex(ValueError, "downgrade"):
            check_update(current, validate(INFO.replace("42", "43"), SIGNER, FILES))
        with self.assertRaisesRegex(ValueError, "certificates"):
            check_update(current, validate(INFO, SIGNER[:-1] + "b", FILES))
        with self.assertRaisesRegex(ValueError, "standalone"):
            validate(INFO.replace(APP, "other.example"), SIGNER, FILES, previous=True)

    def test_rejects_incomplete_packages(self):
        for old, new in [("MainActivity", "NoLauncher"), ("minSdkVersion:'24'", "sdkVersion:'31'"),
                         ("targetSdkVersion", "missing"), ("versionCode=", "split='config' versionCode="),
                         ("versionName", "missing"), ("targetSdkVersion", "application-debuggable\ntargetSdkVersion")]:
            with self.subTest(field=old), self.assertRaises(ValueError):
                validate(INFO.replace(old, new), SIGNER, FILES)
        for name in FILES:
            with self.subTest(file=name), self.assertRaises(ValueError):
                validate(INFO, SIGNER, FILES - {name})


if __name__ == "__main__":
    unittest.main()
