"""Exercise the shipped driver, including both compiler paths, from outside the repo."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

DRIVER = Path(sys.argv.pop(1) if len(sys.argv) > 1 else "./vyrun").resolve()
FRONT = DRIVER.parent / ("runes.exe" if os.name == "nt" else "runes")


class NativeTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="vyr native ")
        self.addCleanup(self.tmp.cleanup)
        self.cwd = Path(self.tmp.name)
        self.source = self.cwd / "main.vyr"

    def invoke(self, *args, status=0):
        p = subprocess.run(
            [sys.executable, DRIVER, *args],
            cwd=self.cwd,
            capture_output=True,
            timeout=120,
        )
        if status is None:
            self.assertNotEqual(p.returncode, 0)
        else:
            self.assertEqual(p.returncode, status, (args, p.stdout, p.stderr))
        return p

    def compare(self, text, expected, *, c=True):
        self.source.write_text(text, encoding="utf-8")
        for backend in [["--dev"], ["--release"]] + ([["--c"]] if c else []):
            with self.subTest(backend=backend):
                output = self.invoke("run", *backend, self.source).stdout
                self.assertEqual(
                    output.replace(b"\r\n", b"\n"), expected.encode("utf-8")
                )

    def test_control(self):
        self.compare(
            """
        f choose(x: i32) = r: i32 {
            return if x > 0 { x } else { 0 }
        }
        f main() {
            i32 n = 0
            while n < 2 { n = n + 1 }
            loop { if n == 2 { break } }
            print(choose(-4), " ", choose(42), " ", n)
        }
        """,
            "0 42 2\n",
            c=False,
        )

    def test_array_index_and_copy(self):
        self.compare(
            """
        f main() {
            [3]i32 values = [20, 20, 2]
            [3]i32 copy = []
            copy = values
            values[0] = 0
            i32 n = 0
            for (copy) |v, i| {
                if i == 1 { continue }
                n = n + v
            }
            [2]u8 pair = [0, 1]
            pair = [2, 3]
            print(n, " ", pair[0])
        }
        """,
            "22 2\n",
        )

    def test_range_capture_and_limits(self):
        self.compare(
            """
        f main() {
            i32 n = 4
            for (0..n) |v| {
                print(v)
                n = n - 1
                v = v + 1
            }
            for (2147483646..=2147483647) |v| { print(v) }
            for (5..=4) |v| { print(v) }
        }
        """,
            "0\n1\n2\n3\n2147483646\n2147483647\n",
        )

    def test_width_and_remainder(self):
        self.compare(
            """
        f ident(x: u64) = y: u64 { y = x }
        f main() {
            i32 small = -2147483648
            i32 neg = -1
            u8 b = 255
            i64 wide = -4294967296
            u64 top = 18446744073709551615
            print(small % neg, " ", b < 256, " ", wide, " ", ident(8589934592), " ", top)
        }
        """,
            "0 true -4294967296 8589934592 18446744073709551615\n",
        )

    def test_shift_and_short_circuit(self):
        self.compare(
            """
        f main() {
            i32 z = 0
            i32 n = -5
            print(true or 10 / z > 1, " ", false and 10 / z > 1, " ", n >> 1, " ", n << 2)
        }
        """,
            "true false -3 -20\n",
        )

    def test_text(self):
        self.compare(
            'f main() { print("¿Vyrun?", " ", true, " ", 42) }', "¿Vyrun? true 42\n"
        )

    def test_traps(self):
        for body in [
            "i32 x = 2147483647 print(x + 1)",
            "i32 x = -2147483648 print(x / -1)",
            "u32 x = 0 print(x - 1)",
            "i32 x = 0 print(12 / x)",
            "i32 x = 1 print(x << 32)",
            "i32 x = 1 print(x << 31)",
            "[2]i32 a = [1, 2] i32 i = -1 print(a[i])",
            "[2]i32 a = [1, 2] i32 i = 2 a[i] = 0",
        ]:
            with self.subTest(body=body):
                self.source.write_text("f main() { " + body + " }")
                self.invoke("run", "--release", self.source, status=101)

    def test_failed_lowering_is_explicit_and_atomic(self):
        src = DRIVER.parent / "src/tests/samples/core_codegen_struct.runes"
        old = self.cwd / "out.ll"
        old.write_bytes(b"keep")
        self.invoke("check", src)
        self.invoke("check", "--native", src, status=None)
        p = self.invoke("emit-ir", src, "-o", old, status=None)
        self.assertIn(b"--c", p.stderr)
        self.assertEqual(old.read_bytes(), b"keep")
        self.assertEqual(self.invoke("run", "--c", src).stdout.strip(), b"43")

    def test_targets_and_outputs(self):
        host = subprocess.check_output([FRONT, "--host-info"], text=True).strip()
        self.source.write_text("f main() { print(42) }")
        other = "linux-x64" if host != "x86_64-unknown-linux-gnu" else "macos-arm64"
        self.invoke("run", "--target", other, self.source, status=2)
        self.invoke("emit-ir", "--target", "windows-arm64", self.source, "-o", "app.ll")
        ir = (self.cwd / "app.ll").read_text()
        self.assertIn('target triple = "aarch64-w64-windows-gnu"', ir)
        self.assertIn("define i32 @main(", ir)
        self.invoke("build", self.source, "-o", self.source, status=2)
        manifest = self.cwd / "vyrun.toml"
        (self.cwd / "src").mkdir()
        manifest.write_text('[project]\nname = "sample"\nentry = "main.vyr"\n')
        self.invoke("build", "-o", self.source, status=2)
        self.assertEqual(self.invoke("run").stdout.strip(), b"42")

    def test_module(self):
        (self.cwd / "helper.vyr").write_text("pub f answer() = r: i32 { r = 42 }")
        self.compare(
            "mod helper\nuse helper.answer\nf main() { print(answer()) }", "42\n"
        )


if __name__ == "__main__":
    unittest.main(verbosity=2)
