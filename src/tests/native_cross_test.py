#!/usr/bin/env python3
"""Check object and executable formats for all hosted targets without emulation."""

from __future__ import annotations

import pathlib
import platform
import struct
import subprocess
import sys
import tempfile


# Values are ELF e_machine, Mach-O cputype, and COFF Machine, respectively.
MACHINES = {
    "x86_64": {"linux": 62, "macos": 0x01000007, "windows": 0x8664},
    "aarch64": {"linux": 183, "macos": 0x0100000C, "windows": 0xAA64},
}
ARCH_ALIASES = {"x86_64": "x64", "aarch64": "arm64"}


def check_header(path: pathlib.Path, system: str, arch: str, executable: bool) -> None:
    data = path.read_bytes()
    expected = MACHINES[arch][system]
    if system == "linux":
        # ELF64, little endian, System V or Linux ABI.
        assert len(data) >= 64 and data[:7] == b"\x7fELF\x02\x01\x01", path
        assert data[7] in (0, 3), path
        kind, machine = struct.unpack_from("<HH", data, 16)
        # Both ET_EXEC and position-independent ET_DYN are valid executables.
        assert kind in ((2, 3) if executable else (1,)), path
        if executable:
            assert struct.unpack_from("<Q", data, 24)[0] != 0, path
    elif system == "macos":
        assert len(data) >= 32 and data[:4] == b"\xcf\xfa\xed\xfe", path
        machine, _, kind = struct.unpack_from("<III", data, 4)
        assert kind == (2 if executable else 1), path  # MH_EXECUTE or MH_OBJECT
    else:
        # COFF objects start at the file header. Executables prepend DOS and PE.
        offset = 0
        if executable:
            assert len(data) >= 64 and data[:2] == b"MZ", path
            pe = struct.unpack_from("<I", data, 60)[0]
            assert data[pe:pe + 4] == b"PE\0\0", path
            offset = pe + 4
        assert len(data) >= offset + 20, path
        machine, sections, optional, flags = struct.unpack_from("<HH12xHH", data, offset)
        assert sections > 0, path
        if executable:
            assert flags & 2 and not flags & 0x2000, path  # Executable, not DLL.
            assert optional >= 2 and len(data) >= offset + 20 + optional, path
            assert struct.unpack_from("<H", data, offset + 20)[0] == 0x20B, path
        else:
            assert optional == 0 and not flags & 2, path
    assert machine == expected, (path, hex(machine), hex(expected))


def check_target(driver: pathlib.Path, root: pathlib.Path, system: str, arch: str) -> None:
    alias = f"{system}-{ARCH_ALIASES[arch]}"
    directory = root / alias
    directory.mkdir()
    source = directory / "main.vyr"
    obj = directory / ("app.obj" if system == "windows" else "app.o")
    app = directory / ("app.exe" if system == "windows" else "app")
    env = "none" if system == "macos" else "gnu"
    # An incorrect cfg removes the only definition called by main.
    source.write_text(
        f'#[cfg(all(target_os = "{system}", target_arch = "{arch}", '
        f'target_env = "{env}", hosted))]\n'
        'f answer() = result: i32 {\n'
        '    result = 40 + 2\n'
        '}\n'
        'f main() {\n'
        '    print(answer())\n'
        '}\n',
        encoding="utf-8",
    )
    for command, path, executable in (
        (["emit-obj"], obj, False),
        (["build", "--native"], app, True),
    ):
        subprocess.run(
            [sys.executable, str(driver), *command, "--target", alias, str(source), "-o", str(path)],
            check=True, timeout=240,
        )
        check_header(path, system, arch, executable)

    host_os = {"linux": "linux", "darwin": "macos", "win32": "windows"}.get(sys.platform)
    host_arch = platform.machine().lower()
    host_arch = {"amd64": "x86_64", "arm64": "aarch64"}.get(host_arch, host_arch)
    if (system, arch) == (host_os, host_arch):
        output = subprocess.check_output([str(app)], text=True, timeout=10)
        assert output == "42\n", (alias, output)
        print(f"{alias}: object, executable, and host execution passed")
    else:
        print(f"{alias}: object and executable headers passed")


def main() -> None:
    driver = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "./vyrun").resolve()
    with tempfile.TemporaryDirectory(prefix="vyr-cross-") as temp:
        for system in ("linux", "macos", "windows"):
            for arch in ARCH_ALIASES:
                check_target(driver, pathlib.Path(temp), system, arch)


if __name__ == "__main__":
    main()
