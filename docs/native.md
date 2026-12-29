# Vyrun native builds

Vyrun reuses the Runes C11 frontend, resolver, type checker, specialization,
module loader and reachability analysis. The default driver lowers the checked
tree directly to LLVM IR. Clang or Zig compiles this IR to a machine object and
links it with the platform CRT. The resulting executable needs neither Python
nor an LLVM installation. It still needs the target system libraries.

## Quick start

Use Python 3.10 or later. A C11 compiler and Make build the frontend on a Unix
host. Zig can bootstrap it on Windows or when Make or GCC is missing. Clang
with opaque-pointer IR support and a system linker suffice for local builds.
Install Zig 0.14.1 for the full cross-link matrix. For example, in a virtual
environment, run the following from the repository root.

```sh
python3 -m pip install ziglang==0.14.1
python3 vyrun run src/examples/native.vyr
python3 vyrun build --release --target macos-arm64 src/examples/native.vyr -o build/demo-mac
python3 vyrun build --release --target windows-x64 src/examples/native.vyr -o build/demo.exe
python3 vyrun emit-ir src/examples/native.vyr -o build/demo.ll
python3 vyrun emit-obj --target linux-arm64 src/examples/native.vyr -o build/demo.o
```

On Windows use `python vyrun` or `py -3 vyrun`. On Unix use `./vyrun`.
Set `ZIG` to an absolute executable path to pin the toolchain. Otherwise the
driver can find Zig on PATH or in the active Python environment. A host with
Clang may use Clang for its local target. The first build compiles the frontend
into `runes` or `runes.exe`. The source tree must be writable.

## Targets

| Driver alias | Target triple | Object and executable |
|---|---|---|
| linux-x64 | x86_64-unknown-linux-gnu | ELF64 |
| linux-arm64 | aarch64-unknown-linux-gnu | ELF64 |
| macos-x64 | x86_64-apple-darwin | Mach-O 64 |
| macos-arm64 | aarch64-apple-darwin | Mach-O 64 |
| windows-x64 | x86_64-w64-windows-gnu | COFF and PE32+ |
| windows-arm64 | aarch64-w64-windows-gnu | COFF and PE32+ |

`vyrun targets` lists the hosted targets. Windows uses the GNU ABI. The driver
does not produce MSVC objects, signed installers or notarized Mac releases.
The macOS ARM64 IR spells the architecture `arm64` while `#[cfg]` uses
`aarch64`. Target selection occurs before conditional declarations are
expanded. An explicit `--target` takes priority over the manifest, followed
by the host default. The `run` command refuses a different target.

Use `vyrun.toml` for a new project. The nearest parent manifest wins and
`vyrun.toml` takes precedence over `runes.toml` at the same level. Existing
`.runes` files import `.vyr` files and vice versa. Defining both versions
of a module at the same location is ambiguous. See [module resolution](reference/modules-ffi-tooling.md).

## What compiles

- `check` runs the frontend. `check --native` also attempts LLVM lowering and
  `check --c` tests C emission. Neither requires a linker.
- `build` and `run` default to direct LLVM emission. Development uses `-O0`.
  Pass `--release` for `-O3`. Both keep checked operations.
- The native subset covers root `main`, direct positional calls, named results,
  integers, booleans, literal strings, printing, fixed scalar arrays, conditionals
  including `return if`, loops and by-value iteration with optional indices.
  Range bounds are each evaluated once. Assigning to the capture leaves the
  loop counter unchanged. Overflow in addition, subtraction, multiplication,
  negation of a signed minimum held in a variable, invalid division, invalid
  shifts and out-of-bounds indexing stop the program with exit code 101.
- Use `vyrun run --c src/examples/language_tour.runes` for the larger bootstrap
  language including structs, heap allocation, pointers, FFI and runtime
  services. Unsupported native constructs produce diagnostics. The driver never
  silently changes backends. The legacy `runec` driver builds for the host.
  The C runtime object cache lives under `build/runtime`.
- The existing OS-specific filesystem and raw syscall support remains Linux
  x86-64 only. Windows host paths use the active system code page.
  Target support for core programs does not imply standard library parity.
  Freestanding profiles still require a custom runtime and linker setup.

## Verify a change

Install the Z3 command-line tool or a discoverable native Z3 library. The
verifier is optional and adds no solver calls to the compiled program.

```sh
./vyrun verify --against src/examples/verify/base.vyr src/examples/verify/fixed.vyr --allow-zero-if idle --json
./vyrun verify --against src/examples/verify/base.vyr src/examples/verify/overflow.vyr --allow-zero-if idle --json --replay
```

The contract requires both versions to finish without traps for every input.
The replacement must return zero when `idle` holds and preserve the original
result otherwise. Omit `--allow-zero-if` to require equality everywhere.

The first comparison covers all 8,589,934,592 combinations of a `u32` and
a boolean symbolically. The second has a counterexample because adding 99
can overflow. Replay compiles and runs each version with the witness on the
host. Exit codes are 0 for `proved`, 1 for `violated` and 2 for `unknown`.
Treat unknown as an unresolved obligation.

This is an experimental source-level bit-vector model. It reads the checked
frontend AST dump for one pure function in each file with the same signature,
`i32`, `u32` and `bool` values, supported arithmetic, branches and a single
result assignment or return per path. Pointers, allocation, loops, calls and
unmodeled conversions are outside its scope. The argument depends on the AST
reader, translation and solver. It gives no proof of LLVM lowering, binary
equivalence, general memory safety or execution speed.

## Tests

```sh
make test-native
make test-cross
make test-native-inventory
make test-verify
make test test-samples test-codegen
```

The native suite executes development and release binaries, compares supported
cases with C, and tests failed builds. The cross suite checks machine identifiers,
object kinds, executable headers and host output. Only running a program on its
destination validates that host. The broader bootstrap regression suite expects
Linux x86-64.

The initial Linux x86-64 native inventory compiles 20 of the 134 bootstrap
fixtures directly. Fifteen match the C output and five detect the same invalid
operations. The other 114 require C emission. Run `make test-native-inventory`
to update these counts and see the first unsupported construct in each program.
The check fails on a regression in an existing case, a frontend failure or an
invalid LLVM module.
