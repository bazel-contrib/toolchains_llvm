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
        self.assertEqual(validate(actions()), (1, 1))

    def test_absolute_archiver_uses_distribution_binary(self):
        document = actions()
        document["actions"][0]["arguments"][0] = "/opt/llvm/bin/llvm-libtool-darwin"
        self.assertEqual(validate(document, absolute=True), (1, 1))

    def test_absolute_mode_rejects_relative_wrapper(self):
        with self.assertRaisesRegex(ValueError, "must invoke llvm-libtool-darwin directly"):
            validate(actions(), absolute=True)

    def test_missing_actions_fail(self):
        with self.assertRaises(ValueError):
            validate({"actions": []})

    def test_linux_clang_selects_lld_for_darwin(self):
        document = actions()
        args = document["actions"][1]["arguments"]
        args[args.index("--ld-path=ld64.lld")] = "-fuse-ld=lld"
        self.assertEqual(validate(document), (1, 1))

    def test_wrong_archiver_and_elf_flags_fail(self):
        for index, args in ((0, ["bin/llvm-ar", "rcs", "libc.a"]),
                            (1, ["cc_wrapper.sh", "--target=arm64-apple-macosx13.0", "--ld-path=ld64.lld", "-isysroot", "sdk", "-Wl,--hash-style=gnu"])):
            document = copy.deepcopy(actions())
            document["actions"][index]["arguments"] = args
            with self.assertRaises(ValueError):
                validate(document)
