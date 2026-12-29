#!/usr/bin/env python3
"""Exercise compiler host paths separately from the emitted target."""

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def check_host(compiler: Path, root: Path) -> None:
    # Pass a bare argv[0] and keep the standard library next to the executable.
    binary = root / compiler.name
    shutil.copy2(compiler, binary)
    shutil.copytree(Path(__file__).resolve().parents[1] / "std", root / "src/std")
    project = root / "project with spaces"
    src = project / "src"
    child = src / "nested"
    module_dirs = [root / "extra modules", root / "other"]
    for path in [child, *module_dirs]:
        path.mkdir(parents=True)
    entry = src / "main.runes"
    entry.write_text("mod helper\nuse helper.answer\nf main() { print(answer()) }\n")
    (module_dirs[1] / "helper.runes").write_text(
        "pub f answer() = result: i32 {\n    result = 42\n}\n"
    )
    manifest = project / "runes.toml"
    name = "test" * 300
    manifest.write_bytes(
        f'[project]\r\nname = "{name}"\r\nentry = "src/main.runes"'.encode()
    )
    env = os.environ.copy()
    env.pop("RUNES_STDLIB", None)
    env["RUNES_PATH"] = os.pathsep.join(map(str, [*module_dirs, src]))

    def run(*args: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            [binary.name, "--prelude", *args], executable=str(binary),
            cwd=child, env=env, capture_output=True, text=True, timeout=15,
        )

    info = run("--project-info")
    assert info.returncode == 0, info.stderr
    rows = [line.split(": ", 1) for line in info.stdout.splitlines()]
    fields = dict(rows)
    assert fields["project"] == name
    assert Path(fields["manifest"]) == manifest
    assert Path(fields["entry"]) == entry
    assert Path(fields["stdlib"]) == root / "src/std"
    assert [Path(v) for k, v in rows if k == "module-root"] == [src, *module_dirs]
    checked = run()
    assert checked.returncode == 0, checked.stderr

    # Migrate in place, starting with the manifest and imported modules.
    # Keep the old project intact so an explicit --project still works.
    modern = project / "vyrun.toml"
    main = src / "main.vyr"
    modern.write_text(
        '[project]\nname = "modern"\nentry = "src/main.vyr"\n'
        '[dependencies]\nshared = "pkg"\n'
    )
    main.write_text(
        "mod helper\nmod nested\nuse helper.answer\nuse nested.increment\n"
        "use shared.other\nf main() { print(answer() + increment() + other()) }\n"
    )
    (project / "pkg").mkdir()
    (project / "pkg/mod.vyr").write_text("pub f other() = r: i32 { r = 2 }\n")
    (child / "mod.vyr").write_text("pub f increment() = r: i32 { r = 1 }\n")
    assert "project: modern" in run("--project-info").stdout.splitlines()
    old = run("--project", str(manifest), "--project-info")
    assert f"project: {name}" in old.stdout.splitlines()
    mixed = run()
    assert mixed.returncode == 0, mixed.stderr
    helper = module_dirs[1] / "helper.runes"
    shutil.copy2(helper, helper.with_suffix(".vyr"))
    conflict = run()
    assert conflict.returncode != 0 and "Module 'helper' is ambiguous" in conflict.stderr
    helper.unlink()
    for stem in ["mod", "prelude"]:
        path = root / "src/std" / (stem + ".runes")
        path.rename(path.with_suffix(".vyr"))
    ir = root / "out.ll"
    generated = run("--emit-ir", str(ir))
    assert generated.returncode == 0, generated.stderr
    saved = ir.read_bytes()
    assert b"target triple" in saved
    # An error during native lowering must leave a previous output intact.
    refused = run("--target", "x86_64-unknown-runes-none", "--emit-ir", str(ir))
    assert refused.returncode != 0 and ir.read_bytes() == saved
    modern.unlink()
    entry.unlink()
    assert run("--project-info").returncode != 0, "missing entry accepted"
    host = subprocess.check_output(
        [str(binary), "--host-info"], cwd=child, env=env, text=True, timeout=15,
    )
    assert host.strip() == fields["target"]
    assert run("--host-info").returncode != 0, "--host-info must be used alone"
    # Without a manifest the parent walk must terminate, even at a drive root.
    manifest.unlink()
    assert run("--target-info").returncode == 0


if __name__ == "__main__":
    compiler = Path(sys.argv[1]).resolve()
    if os.name == "nt" and not compiler.is_file():
        compiler = compiler.with_suffix(".exe")
    with tempfile.TemporaryDirectory() as temp:
        check_host(compiler, Path(temp).resolve())
