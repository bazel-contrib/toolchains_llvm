import copy
import unittest

from check_darwin_actions import validate


def actions():
    return {"targets": [{"id": 1, "label": "//:c_part"}, {"id": 2, "label": "//:payload"}, {"id": 3, "label": "@kido//:host_launcher"}], "actions": [
        {"targetId": 1, "mnemonic": "CppArchive", "arguments": ["bin/libtool", "-static", "-o", "libc.a"]},
        {"targetId": 2, "mnemonic": "CppLink", "arguments": ["cc_wrapper.sh", "--target=arm64-apple-macosx13.0", "--ld-path=ld64.lld", "-isysroot", "sdk"]},
        {"targetId": 3, "mnemonic": "CppLink", "arguments": ["clang", "host_launcher.cc", "-Wl,--hash-style=gnu"]},
    ]}


class DarwinActionsTest(unittest.TestCase):
    def test_darwin_actions(self):
        self.assertEqual(validate(actions(), "bin/libtool"), (1, 1))

    def test_absolute_archiver_uses_distribution_binary(self):
        document = actions()
        document["actions"][0]["arguments"][0] = "/opt/llvm/bin/llvm-libtool-darwin"
        self.assertEqual(validate(document, "/opt/llvm/bin/llvm-libtool-darwin", absolute=True), (1, 1))

    def test_absolute_mode_rejects_relative_wrapper(self):
        with self.assertRaisesRegex(ValueError, "must invoke llvm-libtool-darwin directly"):
            validate(actions(), "bin/libtool", absolute=True)

    def test_unrelated_archivers_with_matching_names_are_rejected(self):
        for actual, expected, absolute in (
            ("/usr/bin/libtool", "external/config/bin/libtool", False),
            ("external/other/bin/libtool", "external/config/bin/libtool", False),
            ("/tmp/x/llvm-libtool-darwin", "/opt/llvm/bin/llvm-libtool-darwin", True),
        ):
            document = actions()
            document["actions"][0]["arguments"][0] = actual
            with self.assertRaisesRegex(ValueError, "must use the configured archiver"):
                validate(document, expected, absolute=absolute)

    def test_missing_actions_fail(self):
        with self.assertRaises(ValueError):
            validate({"actions": []}, "bin/libtool")

    def test_linux_clang_selects_lld_for_darwin(self):
        document = actions()
        args = document["actions"][1]["arguments"]
        args[args.index("--ld-path=ld64.lld")] = "-fuse-ld=lld"
        self.assertEqual(validate(document, "bin/libtool"), (1, 1))

    def test_wrong_archiver_and_elf_flags_fail(self):
        for index, args in ((0, ["bin/llvm-ar", "rcs", "libc.a"]),
                            (1, ["cc_wrapper.sh", "--target=arm64-apple-macosx13.0", "--ld-path=ld64.lld", "-isysroot", "sdk", "-Wl,--hash-style=gnu"])):
            document = copy.deepcopy(actions())
            document["actions"][index]["arguments"] = args
            with self.assertRaises(ValueError):
                validate(document, "bin/libtool")
