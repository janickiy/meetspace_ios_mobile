import unittest

from ci_simulators import ios_runtime_version


class RuntimeVersionTests(unittest.TestCase):
    def test_numeric_versions(self):
        prefix = "com.apple.CoreSimulator.SimRuntime.iOS-"
        for suffix, expected in [("18", (18,)), ("26-3", (26, 3)), ("18-5-1", (18, 5, 1))]:
            with self.subTest(suffix=suffix):
                self.assertEqual(ios_runtime_version(prefix + suffix), expected)

    def test_device_qualifier_does_not_change_version_or_sort_order(self):
        runtime = "com.apple.CoreSimulator.SimRuntime.iOS-27-2"
        self.assertEqual(ios_runtime_version(runtime + "-iPhone19-4"), (27, 2))
        self.assertEqual(ios_runtime_version(runtime), (27, 2))

    def test_ignores_other_platforms_and_missing_version(self):
        for suffix in ["tvOS-27-2", "watchOS-26", "iOS-", "iOS-unknown", "iOS-27--2"]:
            with self.subTest(suffix=suffix):
                self.assertEqual(ios_runtime_version("com.apple.CoreSimulator.SimRuntime." + suffix), ())


if __name__ == "__main__":
    unittest.main()
