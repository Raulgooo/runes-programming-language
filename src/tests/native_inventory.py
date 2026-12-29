"""Compare the direct emitter with the Linux x64 C inventory, with no implicit fallback."""

from collections import Counter
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
FRONT = ROOT / "runes"
DRIVER = [sys.executable, ROOT / "vyrun"]
# Only execute fixtures reviewed for standalone execution. The full C inventory
# also includes FFI, filesystem and compile-only programs.
OUTPUT = {
    "array_copy",
    "array_return",
    "cfg",
    "cfg_skips_module",
    "checked_shifts",
    "flex_specialization",
    "forward",
    "inference",
    "module_main_name",
    "module_name_collision",
    "narrow_integer_ops",
    "reachability",
    "realm_overload_functions",
    "realm_overload_imports",
    "when_realm",
}
TRAPS = {
    "bounds_trap",
    "negation_trap",
    "overflow_trap",
    "shift_count_trap",
    "shift_overflow_trap",
}


def run(*args):
    return subprocess.run(args, cwd=ROOT, capture_output=True, timeout=120)


def main():
    if run(FRONT, "--host-info").stdout.strip() != b"x86_64-unknown-linux-gnu":
        sys.exit("the reference C corpus requires a Linux x64 host")
    samples = ROOT / "src/tests/samples"
    files = [
        *samples.glob("core_codegen_*.runes"),
        samples / "core_print_builtin.runes",
        samples / "core_string_ordering.runes",
    ]
    checked, built, skips = set(), 0, Counter()
    with tempfile.TemporaryDirectory() as temp:
        for src in sorted(files):
            if src.read_bytes().startswith(b"-- EXPECT FAIL: "):
                continue
            name = src.stem.removeprefix("core_codegen_")
            inputs = [src]
            if run(FRONT, src).returncode:
                inputs.insert(0, ROOT / "src/tests/fixtures/sample_prelude.runes")
            ir = Path(temp) / "unit.ll"
            proc = run(FRONT, *inputs, "--emit-ir", ir)
            if proc.returncode:
                msg = proc.stderr.decode(errors="replace")
                if (
                    proc.returncode != 1
                    or "[native]" not in msg
                    or name in OUTPUT | TRAPS
                ):
                    sys.exit(f"{src.name} failed unexpectedly\n{msg}")
                skips[msg.split(". Use --c")[0].rsplit(": ", 1)[-1]] += 1
                continue
            common = ["--no-prelude", *inputs]
            if name in OUTPUT | TRAPS:
                llvm = run(*DRIVER, "run", "--release", *common)
                c = run(*DRIVER, "run", "--c", *common)
                if name in OUTPUT:
                    ok = (
                        llvm.returncode == c.returncode == 0 and llvm.stdout == c.stdout
                    )
                else:
                    ok = (
                        llvm.returncode == 101
                        and llvm.stdout == b"Vyrun trap\n"
                        and c.returncode != 0
                        and c.stderr.startswith(
                            (b"Runes arithmetic error", b"Runes bounds error")
                        )
                    )
                if not ok:
                    sys.exit(f"{src.name} disagrees\n{llvm}\n{c}")
                checked.add(name)
            else:
                obj = run(
                    *DRIVER,
                    "emit-obj",
                    "--release",
                    *common,
                    "-o",
                    Path(temp) / "unit.o",
                )
                if obj.returncode:
                    sys.exit(f"{src.name} emitted invalid LLVM IR\n{obj.stderr!r}")
            built += 1
    missing = (OUTPUT | TRAPS) - checked
    if missing:
        sys.exit(f"missing native cases {sorted(missing)}")
    print(f"Native compilation {built}/{built + sum(skips.values())}")
    print(f"Matched {len(OUTPUT)} outputs and {len(TRAPS)} checked traps")
    for reason, count in skips.most_common():
        print(f"  {count:3}  {reason}")


if __name__ == "__main__":
    main()
