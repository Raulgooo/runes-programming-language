"""Compare two total, pure scalar functions using their checked Vyrun ASTs.

One stack function per file. Each path must assign its named result once
or directly return a value. The proof concerns the source fragment only;
--replay checks a counterexample on the native backend, not all codegen.
"""
import argparse
import ctypes as ct
import ctypes.util
from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
FRONTEND = ROOT / ("runes.exe" if sys.platform == "win32" else "runes")
IDENT = r"[A-Za-z_][A-Za-z_0-9]*"
LIMITS = {"u32": (0, 2**32 - 1), "i32": (-2**31, 2**31 - 1)}
SORT = {"u32": "(_ BitVec 32)", "i32": "(_ BitVec 32)", "bool": "Bool"}
ZERO = "#x00000000"
MIN = "#x80000000"


class Unsupported(ValueError):
    """No verdict is valid for this source or solver answer."""


def solve(query):
    """Prefer a Z3 installation on PATH, otherwise use its C library."""
    exe = shutil.which("z3")
    if exe:
        proc = subprocess.run([exe, "-in", "-smt2"], input=query, text=True,
                              capture_output=True, timeout=10)
        if proc.returncode or proc.stderr:
            raise Unsupported("Z3 failed: " + (proc.stderr or proc.stdout)[:200])
        return proc.stdout.strip()
    lib = ct.CDLL(ctypes.util.find_library("z3") or "libz3.so.4")
    ptr, text = ct.c_void_p, ct.c_char_p

    def bind(name, result, *types):
        func = getattr(lib, "Z3_" + name)
        func.restype, func.argtypes = result, types
        return func

    config = bind("mk_config", ptr)()
    ctx = bind("mk_context", ptr, ptr)(config)
    bind("del_config", None, ptr)(config)
    try:
        # The default C error handler exits the process on malformed input.
        bind("set_error_handler", None, ptr, ptr)(ctx, None)
        raw = bind("eval_smtlib2_string", text, ptr, text)(ctx, query.encode())
        if not raw or bind("get_error_code", ct.c_int, ptr)(ctx):
            raise Unsupported("Z3 rejected the query")
        return raw.decode().strip()
    finally:
        bind("del_context", None, ptr)(ctx)


@dataclass(frozen=True)
class Term:
    kind: str
    value: str
    ok: str = "true"

    def as_type(self, kind):
        if self.kind == kind:
            return self
        if self.kind == "literal" and kind in LIMITS:
            num = int(self.value)
            low, high = LIMITS[kind]
            if low <= num <= high:
                return Term(kind, "#x%08x" % (num & 0xffffffff))
        raise Unsupported(f"cannot interpret {self.kind} as {kind}")


def unify(left, right):
    # The frontend gives an uncontextualized integer literal type i32.
    kind = left.kind if left.kind != "literal" else right.kind
    if kind == "literal":
        kind = "i32"
    return left.as_type(kind), right.as_type(kind)


class Reader:
    """Read only explicitly modeled AST nodes. Keep SMT identifiers synthetic."""

    def __init__(self, dump, prefix):
        # In the compiler's dump, a bare return followed by an unreachable
        # expression differs from "return expression" only in indentation.
        # Check each edge of the tree, including both arms of every branch.
        self.lines = dump.splitlines()
        self.pos = 0
        self.prefix = prefix
        self.params = {}
        self.definitions = []

    def peek(self):
        return self.lines[self.pos].lstrip(" ") if self.pos < len(self.lines) else "<end>"

    def take(self, depth):
        node = self.peek()
        if self.pos == len(self.lines) or self.lines[self.pos] != "  " * depth + node:
            raise Unsupported("missing or misplaced AST node: " + node)
        self.pos += 1
        return node

    def expect(self, depth, label):
        got = self.take(depth)
        if got != label:
            raise Unsupported(f"expected {label}, got {got}")

    def read_name(self, depth, pattern):
        node = self.take(depth)
        match = re.fullmatch(pattern, node)
        if not match:
            raise Unsupported(f"unsupported declaration: {node}")
        return match[1]

    def read_type(self, depth):
        return self.read_name(depth, r"TypeExpr kind=named name='(i32|u32|bool)'")

    def term(self, kind, value, ok):
        # Name every intermediate so nested checks grow linearly in AST size.
        name = self.prefix + str(len(self.definitions))
        self.definitions.append(f"(define-fun {name} () {SORT[kind]} {value})")
        self.definitions.append(f"(define-fun {name}_ok () Bool {ok})")
        return Term(kind, name, name + "_ok")

    def binary(self, op, a, b):
        a, b = unify(a, b)
        kind = a.kind
        x, y = a.value, b.value
        ok = f"(and {a.ok} {b.ok})"
        if op in ("and", "or") and kind == "bool":
            # Only evaluate the right operand on the path that uses it.
            when = x if op == "and" else f"(not {x})"
            return self.term(kind, f"({op} {x} {y})",
                             f"(and {a.ok} (=> {when} {b.ok}))")
        if op in ("==", "!="):
            cmp = "=" if op == "==" else "distinct"
            return self.term("bool", f"({cmp} {x} {y})", ok)
        if kind == "bool":
            raise Unsupported("unsupported bool operator " + op)
        signed = kind == "i32"
        prefix = "bvs" if signed else "bvu"
        relation = {"<": "lt", "<=": "le", ">": "gt", ">=": "ge"}
        if op in relation:
            return self.term("bool", f"({prefix}{relation[op]} {x} {y})", ok)
        if op in ("+", "-", "*"):
            # A 64-bit product fits two 32-bit operands. Round-tripping through
            # the result width also detects signed overflow and unsigned borrow.
            ext = "(_ sign_extend 32)" if signed else "(_ zero_extend 32)"
            op = {"+": "bvadd", "-": "bvsub", "*": "bvmul"}[op]
            wide = f"({op} ({ext} {x}) ({ext} {y}))"
            low = f"((_ extract 31 0) {wide})"
            return self.term(kind, low, f"(and {ok} (= {wide} ({ext} {low})))")
        if op in ("/", "%"):
            # bvsdiv truncates toward zero. Both backends define MIN % -1
            # to be zero, while MIN / -1 is a checked arithmetic trap.
            guard = f"(distinct {y} {ZERO})"
            if signed and op == "/":
                guard = f"(and {guard} (not (and (= {x} {MIN}) (= {y} #xffffffff))))"
            operation = prefix + ("div" if op == "/" else "rem")
            return self.term(kind, f"({operation} {x} {y})", f"(and {ok} {guard})")
        raise Unsupported("unsupported operator " + op)

    def branch(self, depth, statement):
        arm = self.statement if statement else self.expr
        self.expect(depth + 1, "Condition:")
        condition = self.expr(depth + 2).as_type("bool")
        self.expect(depth + 1, "Then:")
        self.expect(depth + 2, "Block")
        yes = arm(depth + 3)
        self.expect(depth + 1, "Else:")
        if self.peek() == "Block":
            self.take(depth + 2)
            no = arm(depth + 3)
        elif self.peek() == "IfStmt":
            no = arm(depth + 2)
        else:
            raise Unsupported("expected else block")
        # An if-expression takes its type from the first branch. In
        # particular, a bare integer there defaults to i32.
        if yes.kind == "literal":
            yes = yes.as_type("i32")
        no = no.as_type(yes.kind)
        value = f"(ite {condition.value} {yes.value} {no.value})"
        ok = f"(and {condition.ok} (ite {condition.value} {yes.ok} {no.ok}))"
        return self.term(yes.kind, value, ok)

    def expr(self, depth):
        node = self.take(depth)
        if match := re.fullmatch(r"IntLiteral value=([0-9]+)", node):
            return Term("literal", match[1])
        if match := re.fullmatch(r"BoolLiteral value=(true|false)", node):
            return Term("bool", match[1])
        if match := re.fullmatch(f"Identifier name='({IDENT})'", node):
            if match[1] in self.params:
                return self.params[match[1]]
        if node == "IfStmt":
            return self.branch(depth, False)
        if node.startswith("BinaryExpr op="):
            left = self.expr(depth + 1)
            right = self.expr(depth + 1)
            return self.binary(node.split("=", 1)[1], left, right)
        if node == "UnaryExpr op=!":
            inner = self.expr(depth + 1).as_type("bool")
            return self.term("bool", f"(not {inner.value})", inner.ok)
        if node == "UnaryExpr op=-":
            if self.peek().startswith("IntLiteral "):
                return Term("literal", "-" + self.expr(depth + 1).value)
            inner = self.expr(depth + 1)
            if inner.kind == "literal" and int(inner.value) == -(2**31):
                raise Unsupported("use an explicit i32 cast before negating the minimum literal")
            inner = inner.as_type("i32")
            return self.term("i32", f"(bvneg {inner.value})",
                             f"(and {inner.ok} (distinct {inner.value} {MIN}))")
        if node == "CastExpr kind=0":
            self.expect(depth + 1, "Expr:")
            val = self.expr(depth + 2)
            self.expect(depth + 1, "Target Type:")
            return val.as_type(self.read_type(depth + 2))
        raise Unsupported("unsupported expression: " + node)

    def statement(self, depth):
        node = self.take(depth)
        if node == "IfStmt":
            return self.branch(depth, True)
        if node == "Assign":
            self.expect(depth + 1, "Target:")
            self.expect(depth + 2, f"Identifier name='{self.result_name}'")
            self.expect(depth + 1, "Value:")
            return self.expr(depth + 2).as_type(self.return_type)
        if node == "ReturnStmt":
            return self.expr(depth + 1).as_type(self.return_type)
        raise Unsupported("expected a single result assignment or return, got " + node)

    def read(self):
        self.expect(0, "Program")
        # --no-prelude still lists the compiler's empty standard modules.
        if self.peek() == "ModDecl name='std' is_pub=true":
            self.take(1)
            while re.fullmatch(f"ModDecl name='{IDENT}' is_pub=true", self.peek()):
                self.take(2)
        # FuncDecl prints one additional indentation before its header.
        self.name = self.read_name(2, f"FuncDecl name='({IDENT})' realm=stack "
                                  r"realm_explicit=(?:true|false) is_pub=(?:true|false) is_main=false")
        if self.peek() == "Params:":
            self.take(2)
            while self.peek().startswith("Param "):
                name = self.read_name(3, f"Param name='({IDENT})'")
                if name in self.params or len(self.params) >= 16:
                    raise Unsupported("duplicate parameter or more than 16 parameters")
                self.params[name] = Term(self.read_type(4), f"p{len(self.params)}")
        self.result_name = self.read_name(2, f"Return name='({IDENT})'")
        if self.result_name in self.params:
            raise Unsupported("result shadows a parameter")
        self.return_type = self.read_type(3)
        self.expect(2, "Body:")
        self.expect(3, "Block")
        self.result = self.statement(4)
        if self.pos != len(self.lines):
            raise Unsupported("unexpected additional AST node: " + self.peek())
        self.signature = (self.name, [(k, t.kind) for k, t in self.params.items()], self.return_type)
        return self


def read_function(path, prefix):
    source = path.read_text(encoding="utf-8")
    if (len(source) > 8192 or not re.fullmatch(r"[a-zA-Z0-9_ \t\r\n(),:{}=+\-*/%<>!]+", source)
            or re.search(r"\b(mod|use|extern|unsafe|asm)\b", source)):
        raise Unsupported("outside the single-function source fragment")
    # Avoid decimal literals the bootstrap lexer reads as octal or truncates.
    if re.search(r"\b(?:0[0-9]|0[xX][0-9a-fA-F]{9}|[0-9]{11})", source):
        raise Unsupported("ambiguous or oversized integer literal")
    proc = subprocess.run([FRONTEND, "--no-prelude", "--dump-ast", path],
                          cwd=ROOT, text=True, capture_output=True, timeout=10)
    if proc.returncode or proc.stderr:
        raise Unsupported("frontend rejected input: " + proc.stderr[:300])
    return Reader(proc.stdout, prefix).read()


def contract(old, new, flag):
    if old.signature != new.signature:
        raise Unsupported("function name, parameters and result type must match")
    if flag is not None:
        if old.return_type == "bool" or flag not in old.params or old.params[flag].kind != "bool":
            raise Unsupported("--allow-zero-if needs a boolean parameter and an integer result")
    lines = ["(set-logic QF_BV)", "(set-option :timeout 3000)"]
    for param in old.params.values():
        lines.append(f"(declare-const {param.value} {SORT[param.kind]})")
    for func, name in ((old, "before"), (new, "after")):
        lines.extend(func.definitions)
        lines.append(f"(define-fun {name} () {SORT[func.return_type]} {func.result.value})")
        lines.append(f"(define-fun {name}_ok () Bool {func.result.ok})")
    required = f"(ite {old.params[flag].value} {ZERO} before)" if flag else "before"
    lines += [f"(assert (or (not before_ok) (not after_ok) (distinct after {required})))",
              "(check-sat)"]
    return "\n".join(lines) + "\n"


def decode(value, kind):
    if kind == "bool" and value in ("false", "true"):
        return value == "true"
    if kind != "bool" and re.fullmatch(r"#x[0-9a-fA-F]{8}", value):
        integer = int(value[2:], 16)
        return integer - 2**32 if kind == "i32" and integer >= 2**31 else integer
    raise Unsupported("unsupported Z3 value " + value)


def counterexample(query, func, flag):
    keys = [p.value for p in func.params.values()] + ["before", "after", "before_ok", "after_ok"]
    raw = solve(query + "(get-value (" + " ".join(keys) + "))\n")
    values = dict(re.findall(r"\((\w+)\s+(\w+|#x[0-9a-fA-F]+)\)", raw))
    if not raw.startswith("sat\n") or set(values) != set(keys) or "(error" in raw:
        raise Unsupported("malformed Z3 counterexample")
    inputs = {k: decode(values[t.value], t.kind) for k, t in func.params.items()}

    def outcome(key):
        if not decode(values[key + "_ok"], "bool"):
            return "trap"
        return decode(values[key], func.return_type)

    before, after = outcome("before"), outcome("after")
    expected = 0 if flag and inputs[flag] else before
    if "trap" not in (before, after) and expected == after:
        raise Unsupported("counterexample did not violate the contract")
    return dict(inputs=inputs, before=before, expected=expected, after=after)


def replay(folder, paths, func, witness):
    values = ", ".join(str(x).lower() for x in witness["inputs"].values())
    driver = f"\nf main() {{\n    print({func.name}({values}))\n}}\n"
    results = {}
    for key, path in zip(("before", "after"), paths):
        program = folder / (key + "_replay.vyr")
        # Keep the bytes used for the proof intact, including newline style.
        program.write_bytes(path.read_bytes() + driver.encode("ascii"))
        proc = subprocess.run([sys.executable, ROOT / "vyrun", "run", "--native",
                               "--no-prelude", program],
                              cwd=ROOT, capture_output=True, text=True, timeout=20)
        if proc.returncode == 101 and proc.stdout == "Vyrun trap\n":
            result = "trap"
        elif (proc.returncode == 0 and witness[key] != "trap"
              and proc.stdout == str(witness[key]).lower() + "\n"):
            result = witness[key]
        else:
            raise Unsupported(f"native replay failed for {key}: " +
                              (proc.stderr or proc.stdout)[:240])
        if result != witness[key]:
            raise Unsupported(f"native replay disagrees for {key}")
        results[key] = result
    return results


def verify(args):
    with tempfile.TemporaryDirectory(prefix="vyrun-verify-") as tmp:
        folder = Path(tmp)
        paths = [folder / "base.vyr", folder / "candidate.vyr"]
        hashes = []
        for origin, snap in zip((args.against, args.candidate), paths):
            with origin.open("rb") as stream:
                data = stream.read(8193)
            if len(data) > 8192:
                raise Unsupported("source exceeds 8192 bytes")
            snap.write_bytes(data)
            hashes.append(hashlib.sha256(data).hexdigest())
        old, new = read_function(paths[0], "old"), read_function(paths[1], "new")
        flag = args.allow_zero_if
        query = contract(old, new, flag)
        verdict = solve(query)
        if verdict not in ("sat", "unsat"):
            raise Unsupported("Z3 gave no definitive answer: " + verdict[:100])
        bits = sum(1 if p.kind == "bool" else 32 for p in old.params.values())
        report = dict(verdict="proved" if verdict == "unsat" else "violated",
                      function=old.name, domain=2**bits, source_sha256=hashes,
                      scope="pure scalar source model, checked 32-bit arithmetic",
                      contract="both total, " + (f"{flag} ? 0 : before" if flag else "after == before"))
        if verdict == "sat":
            report["witness"] = counterexample(query, old, flag)
            if args.replay:
                report["native"] = replay(folder, paths, old, report["witness"])
        return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--against", type=Path, required=True, metavar="BASE.vyr")
    parser.add_argument("candidate", type=Path, metavar="NEW.vyr")
    parser.add_argument("--allow-zero-if", metavar="FLAG",
                        help="require zero when the boolean FLAG holds, equality otherwise")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--replay", action="store_true",
                        help="check a counterexample using vyrun run --native")
    args = parser.parse_args()
    start = time.perf_counter()
    try:
        report = verify(args)
    except (ValueError, OSError, subprocess.SubprocessError, RecursionError, AttributeError) as exc:
        report = {"verdict": "unknown", "reason": str(exc)}
    report["elapsed_ms"] = round(1000 * (time.perf_counter() - start), 2)
    if args.json:
        print(json.dumps(report))
    else:
        print(report["verdict"], report.get("reason") or report.get("contract"))
        if "witness" in report:
            print("witness", json.dumps(report["witness"]))
        if "native" in report:
            print("native", json.dumps(report["native"]))
    return {"proved": 0, "violated": 1, "unknown": 2}[report["verdict"]]


if __name__ == "__main__":
    sys.exit(main())
