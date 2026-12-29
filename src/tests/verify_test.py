"""End-to-end tests of the scalar source verifier. Add --replay for native checks."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
VERIFY = ROOT / "src" / "tools" / "verify.py"
REPLAY = "--replay" in sys.argv
if REPLAY:
    sys.argv.remove("--replay")


def function(body, signature="price(n: u32, idle: bool) = r: u32"):
    return f"f {signature} {{\n    {body}\n}}\n"


class VerifyTests(unittest.TestCase):
    def compare(self, expected, base, candidate, *opts):
        with tempfile.TemporaryDirectory() as tmp:
            old = Path(tmp) / "old.vyr"
            new = Path(tmp) / "new.vyr"
            old.write_text(base, encoding="utf-8")
            new.write_text(candidate, encoding="utf-8")
            cmd = [sys.executable, VERIFY, "--against", old, new, "--json", *opts]
            if REPLAY and expected == "violated":
                cmd.append("--replay")
            proc = subprocess.run(cmd, cwd=tmp, capture_output=True, text=True, timeout=60)
            self.assertEqual(proc.returncode, ("proved", "violated", "unknown").index(expected),
                             (proc.stdout, proc.stderr))
            report = json.loads(proc.stdout)
            self.assertEqual(report["verdict"], expected)
            if expected == "unknown":
                self.assertTrue(report["reason"])
            if expected == "violated":
                self.assertIn("inputs", report["witness"])
                if REPLAY:
                    for key in ("before", "after"):
                        self.assertEqual(report["native"][key], report["witness"][key])
            return report

    def test_zero_contract(self):
        old = function("r = if n == 0 { 0 as u32 } else { (n - 1) / 100 + 1 }")
        fixed = function("r = if idle or n == 0 { 0 as u32 } else { (n - 1) / 100 + 1 }")
        report = self.compare("proved", old, fixed, "--allow-zero-if", "idle")
        self.assertEqual(report["domain"], 2**33)
        self.assertNotEqual(*report["source_sha256"])
        self.assertNotIn("witness", report)
        bad = function("r = if idle { 0 as u32 } else { (n + 99) / 100 }")
        w = self.compare("violated", old, bad, "--allow-zero-if", "idle")["witness"]
        self.assertFalse(w["inputs"]["idle"])
        self.assertGreaterEqual(w["inputs"]["n"], 2**32 - 99)
        self.assertEqual(w["after"], "trap")

    def test_strict_equality_and_boolean_output(self):
        sig = "accept(count: i32, ok: bool) = answer: bool"
        old = function("answer = ok and count >= 0", sig)
        new = function("if !ok { answer = false } else { answer = count >= 0 }", sig)
        self.compare("proved", old, new)
        bad = function("answer = ok and count > 0", sig)
        w = self.compare("violated", old, bad)["witness"]
        self.assertEqual(w["inputs"], {"count": 0, "ok": True})
        self.assertIs(w["before"], True)
        self.assertIs(w["after"], False)

    def test_both_versions_must_be_total(self):
        identity = function("r = n")
        overflow = function("r = n + 1")
        w = self.compare("violated", overflow, overflow)["witness"]
        self.assertEqual(w["inputs"]["n"], 2**32 - 1)
        self.assertEqual(w["before"], "trap")
        for expression in ("n - 1", "n * 2", "n / 0"):
            new = function(f"r = {expression}")
            w = self.compare("violated", new, new)["witness"]
            self.assertEqual(w["after"], "trap")
        self.compare("proved", identity, function("return n * 1"))

    def test_signed_division_and_negation(self):
        sig = "flip(x: i32) = value: i32"
        for expression in ("-x", "x / -1"):
            new = function("value = " + expression, sig)
            w = self.compare("violated", new, new)["witness"]
            self.assertEqual(w["inputs"]["x"], -(2**31))
        self.compare("proved", function("value = -7 / 2", sig), function("value = -3", sig))
        self.compare("proved", function("value = x % -1", sig), function("value = 0", sig))
        self.compare("proved", function("value = -7 % 2", sig), function("value = -1", sig))
        self.compare("unknown", function("value = x", sig),
                     function("value = -(-2147483648)", sig))

    def test_return_expression_must_be_a_child(self):
        # The pretty-printer emits the same tokens at different indentation.
        # In the second source the expression after return is unreachable.
        correct = function("return n")
        self.compare("proved", correct, function("r = n"))
        self.compare("unknown", correct, function("return\n    n"))
        self.compare("unknown", correct, function("if idle { return\n    n } else { return n }"))
        self.compare("unknown", correct, function("if idle { return n }"))
        self.compare("proved", correct, function(
            "if idle { return n } else if n == 0 { r = 0 } else { return n }"))

    def test_integer_boundaries_and_signedness(self):
        sig = "fits(x: u32) = ok: bool"
        always = function("ok = true", sig)
        self.compare("proved", always, function("ok = x <= 4294967295", sig))
        self.compare("unknown", always, function("ok = x < -1", sig))
        self.compare("unknown", always, function("ok = x == (-1 as u32)", sig))
        self.compare("unknown", always, function("ok = x < 4294967296", sig))
        self.compare("unknown", always, function("ok = x < 08", sig))
        high = function("ok = x < 4294967295", sig)
        w = self.compare("violated", always, high)["witness"]
        self.assertEqual(w["inputs"]["x"], 2**32 - 1)

    def test_control_flow_guards(self):
        sig = "valid(x: u32) = ok: bool"
        left = function("ok = x == 0 or (x / x == 1)", sig)
        right = function("ok = true", sig)
        self.compare("proved", left, right)
        alternative = function("ok = if x != 0 { x / x == 1 } else { true }", sig)
        self.compare("proved", left, alternative)

    def test_unknown_for_unsupported_or_invalid_input(self):
        old = function("r = n")
        for other in [
            function("r = n", "price(n: i32, idle: bool) = r: i32"),
            function("r = n", "renamed(n: u32, idle: bool) = r: u32"),
            function("r = missing"),
            function("print(n)\n    r = n"),
            function("r = n\n    r = 0"),
            function("r = n as i32 as u32"),
            old + function("return 7", "other() = x: i32"),
            "not a function",
        ]:
            with self.subTest(source=other):
                self.compare("unknown", old, other)
        self.compare("unknown", old, old, "--allow-zero-if", "n")
        self.compare("unknown", old, old, "--allow-zero-if", "missing")


if __name__ == "__main__":
    unittest.main()
