#include "native.h"
#include <setjmp.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

/* Each function is buffered until all entry-block allocas are known.
 * LLVM promotes the locals to SSA. Concrete SSA temporaries are used for
 * every expression, including arguments, in source evaluation order. */
typedef struct Line {
  const char *text;
  struct Line *next;
} Line;
typedef struct {
  Type *type;
  const char *name;
} Value;
typedef struct Local {
  AstNode *decl;
  const char *name;
  Value slot;
  struct Local *prev;
} Local;
typedef struct Fn {
  AstNode *decl;
  const char *name;
  struct Fn *next;
} Fn;
typedef struct {
  FILE *out;
  Arena *arena;
  TypeContext *types;
  jmp_buf error;
  Fn *functions;
  Line *body, **tail, *globals;
  Local *locals;
  Value result;
  bool main, done;
  unsigned serial, strings;
  const char *block, *stop, *step;
} IR;

static _Noreturn void unsupported(IR *ir, AstNode *n, const char *why) {
  fprintf(stderr, "[native] %u:%u: %s. Use --c for the bootstrap backend.\n",
          n ? n->line : 0, n ? n->col : 0, why);
  longjmp(ir->error, 1);
}

static void *allocate(IR *ir, size_t size) {
  void *p = arena_alloc(ir->arena, size);
  if (!p)
    unsupported(ir, NULL, "compiler ran out of memory");
  memset(p, 0, size);
  return p;
}

static const char *formatted(IR *ir, const char *s, va_list args) {
  va_list copy;
  va_copy(copy, args);
  int len = vsnprintf(NULL, 0, s, copy);
  va_end(copy);
  if (len < 0)
    unsupported(ir, NULL, "IR formatting failed");
  char *buf = allocate(ir, (size_t)len + 1);
  vsnprintf(buf, (size_t)len + 1, s, args);
  return buf;
}

static const char *fmt(IR *ir, const char *s, ...) {
  va_list args;
  va_start(args, s);
  const char *text = formatted(ir, s, args);
  va_end(args);
  return text;
}

static void emit(IR *ir, const char *s, ...) {
  va_list args;
  va_start(args, s);
  Line *line = allocate(ir, sizeof(*line));
  line->text = formatted(ir, s, args);
  va_end(args);
  *ir->tail = line;
  ir->tail = &line->next;
}

static const char *temp(IR *ir) { return fmt(ir, "%%v%u", ++ir->serial); }
static const char *label(IR *ir) { return fmt(ir, "b%u", ++ir->serial); }
static void start(IR *ir, const char *name) {
  emit(ir, "%s:", name);
  ir->block = name;
  ir->done = false;
}
static void jump(IR *ir, const char *name) {
  if (!ir->done)
    emit(ir, "  br label %%%s", name);
  ir->done = true;
}
static void branch(IR *ir, const char *condition, const char *yes,
                   const char *no) {
  emit(ir, "  br i1 %s, label %%%s, label %%%s", condition, yes, no);
  ir->done = true;
}
static void guard(IR *ir, const char *failed) {
  const char *ok = label(ir);
  branch(ir, failed, "trap", ok);
  start(ir, ok);
}

static bool primitive(Type *t, const char *s) {
  return t && t->kind == TY_PRIMITIVE && !strcmp(t->as.primitive.name, s);
}

static int bits(Type *t) {
  if (primitive(t, "bool"))
    return 1;
  if (!t || !type_is_integer(t))
    return 0;
  const NumericTypeInfo *i = get_numeric_info(t->as.primitive.name);
  return i ? i->bit_width : 0;
}

static const char *ty(IR *ir, Type *t) {
  if (primitive(t, "void"))
    return "void";
  if (primitive(t, "str"))
    return "%str";
  if (t && t->kind == TY_ARRAY && bits(t->as.array.inner))
    return fmt(ir, "[%zu x %s]", t->as.array.size, ty(ir, t->as.array.inner));
  switch (bits(t)) {
  case 1:
    return "i1";
  case 8:
    return "i8";
  case 16:
    return "i16";
  case 32:
    return "i32";
  case 64:
    return "i64";
  default:
    unsupported(ir, NULL, "unsupported native type");
  }
}

static Value cast(IR *ir, AstNode *n, Value v, Type *t) {
  if (!v.type || !t)
    unsupported(ir, n, "missing conversion type");
  if (type_equals(v.type, t))
    return v;
  int a = bits(v.type), b = bits(t);
  if (!a || !b)
    unsupported(ir, n, "unsupported native conversion");
  if (a == b)
    return (Value){t, v.name};
  const char *r = temp(ir);
  if (b == 1)
    emit(ir, "  %s = icmp ne %s %s, 0", r, ty(ir, v.type), v.name);
  else
    emit(ir, "  %s = %s %s %s to %s", r,
         a > b                        ? "trunc"
         : type_is_signed_int(v.type) ? "sext"
                                      : "zext",
         ty(ir, v.type), v.name, ty(ir, t));
  return (Value){t, r};
}

static Value slot(IR *ir, AstNode *decl, const char *name, Type *t) {
  Local *l = allocate(ir, sizeof(*l));
  l->slot = (Value){t, temp(ir)};
  l->name = name;
  l->decl = decl;
  l->prev = ir->locals;
  ir->locals = l;
  fprintf(ir->out, "  %s = alloca %s\n", l->slot.name, ty(ir, t));
  return l->slot;
}
static Value read_slot(IR *ir, Value p) {
  const char *r = temp(ir);
  emit(ir, "  %s = load %s, ptr %s", r, ty(ir, p.type), p.name);
  return (Value){p.type, r};
}
static void store(IR *ir, AstNode *n, Value p, Value v) {
  v = cast(ir, n, v, p.type);
  emit(ir, "  store %s %s, ptr %s", ty(ir, p.type), v.name, p.name);
}

static Value expression(IR *, AstNode *);
static Value contextual_value(IR *ir, AstNode *n, Type *type) {
  if (!n || n->kind != AST_ARRAY_LITERAL)
    return cast(ir, n, expression(ir, n), type);

  if (!type || type->kind != TY_ARRAY)
    unsupported(ir, n, "missing array type");
  const char *r = "zeroinitializer";
  size_t i = 0;
  for (AstNode *e = n->as.array_literal.elems; e; e = e->next, ++i) {
    if (i >= type->as.array.size)
      unsupported(ir, n, "too many elements for array");
    Value v = cast(ir, e, expression(ir, e), type->as.array.inner);
    const char *next = temp(ir);
    emit(ir, "  %s = insertvalue %s %s, %s %s, %zu", next, ty(ir, type), r,
         ty(ir, v.type), v.name, i);
    r = next;
  }
  return (Value){type, r};
}

static void statement(IR *, AstNode *);

static Value place(IR *ir, AstNode *n) {
  if (n->kind == AST_IDENTIFIER) {
    for (Local *l = ir->locals; l; l = l->prev) {
      if (!strcmp(l->name, n->as.identifier.name) &&
          (!n->resolved_decl || n->resolved_decl == l->decl ||
           l->decl->kind == AST_FOR_STMT))
        return l->slot;
    }
    unsupported(ir, n, "unavailable local or global variable");
  }
  if (n->kind == AST_INDEX_EXPR) {
    Value array = place(ir, n->as.index.target);
    if (array.type->kind != TY_ARRAY)
      unsupported(ir, n, "only fixed arrays support native indexing");
    Value idx =
        cast(ir, n, expression(ir, n->as.index.index), ir->types->type_u64);
    const char *bad = temp(ir), *addr = temp(ir);
    emit(ir, "  %s = icmp uge i64 %s, %zu", bad, idx.name,
         array.type->as.array.size);
    guard(ir, bad);
    emit(ir, "  %s = getelementptr %s, ptr %s, i64 0, i64 %s", addr,
         ty(ir, array.type), array.name, idx.name);
    return (Value){array.type->as.array.inner, addr};
  }
  unsupported(ir, n, "unsupported assignment target");
}

static Value checked(IR *ir, const char *op, Value a, Value b) {
  const char *t = ty(ir, a.type), *pair = temp(ir), *bad = temp(ir),
             *r = temp(ir);
  emit(ir, "  %s = call { %s, i1 } @llvm.%s%s.with.overflow.%s(%s %s, %s %s)",
       pair, t, type_is_signed_int(a.type) ? "s" : "u", op, t, t, a.name, t,
       b.name);
  emit(ir, "  %s = extractvalue { %s, i1 } %s, 0", r, t, pair);
  emit(ir, "  %s = extractvalue { %s, i1 } %s, 1", bad, t, pair);
  guard(ir, bad);
  return (Value){a.type, r};
}

/* Match the bootstrap backend's integer promotions, including comparisons
 * such as u8_value < 256 where narrowing the literal changes the answer. */
static Type *comparison_type(IR *ir, Type *a, Type *b) {
  if (type_equals(a, b))
    return a;
  int wa = bits(a), wb = bits(b);
  bool sa = wa < 32 || type_is_signed_int(a),
       sb = wb < 32 || type_is_signed_int(b);
  if (wa < 32)
    wa = 32;
  if (wb < 32)
    wb = 32;
  bool sign = wa == wb ? sa && sb : wa > wb ? sa : sb;
  if (wa == 64 || wb == 64)
    return sign ? ir->types->type_i64 : ir->types->type_u64;
  return sign ? ir->types->type_i32 : ir->types->type_u32;
}

static Value binary(IR *ir, AstNode *n) {
  TokenKind op = n->as.binary.op;
  Value a = expression(ir, n->as.binary.left);
  if (op == TOKEN_AND || op == TOKEN_OR) {
    const char *before = ir->block, *rhs = label(ir), *end = label(ir);
    bool either = op == TOKEN_OR;
    branch(ir, a.name, either ? end : rhs, either ? rhs : end);
    start(ir, rhs);
    Value b = expression(ir, n->as.binary.right);
    const char *from = ir->block, *r = temp(ir);
    jump(ir, end);
    start(ir, end);
    emit(ir, "  %s = phi i1 [ %d, %%%s ], [ %s, %%%s ]", r, either, before,
         b.name, from);
    return (Value){ir->types->type_bool, r};
  }
  Value b = expression(ir, n->as.binary.right);
  if (!bits(a.type) || !bits(b.type))
    unsupported(ir, n, "native operators require integers or booleans");
  bool cmp = op >= TOKEN_EQ_EQ && op <= TOKEN_GT_EQ;
  Type *type = n->resolved_type;
  if (cmp)
    type = comparison_type(ir, a.type, b.type);
  if (op == TOKEN_SHL || op == TOKEN_SHR) {
    Value count = cast(ir, n, b, ir->types->type_u64);
    const char *bad = temp(ir);
    emit(ir, "  %s = icmp uge i64 %s, %d", bad, count.name, bits(type));
    guard(ir, bad);
  }
  a = cast(ir, n, a, type);
  b = cast(ir, n, b, type);
  bool sign = type_is_signed_int(type);
  const char *t = ty(ir, type), *r = temp(ir), *opcode = NULL;
  switch (op) {
  case TOKEN_PLUS:
    return checked(ir, "add", a, b);
  case TOKEN_MINUS:
    return checked(ir, "sub", a, b);
  case TOKEN_STAR:
    return checked(ir, "mul", a, b);
  case TOKEN_SLASH:
  case TOKEN_PERCENT: {
    const char *zero = temp(ir);
    emit(ir, "  %s = icmp eq %s %s, 0", zero, t, b.name);
    guard(ir, zero);
    if (sign) {
      const char *min = temp(ir), *neg = temp(ir), *bad = temp(ir);
      emit(ir, "  %s = icmp eq %s %s, %llu", min, t, a.name,
           1ULL << (bits(type) - 1));
      emit(ir, "  %s = icmp eq %s %s, -1", neg, t, b.name);
      emit(ir, "  %s = and i1 %s, %s", bad, min, neg);
      if (op == TOKEN_SLASH)
        guard(ir, bad);
      else {
        /* LLVM srem on INT_MIN and -1 is poison. The specified result
         * is zero, so substitute +1 for just this divisor. */
        const char *safe = temp(ir);
        emit(ir, "  %s = select i1 %s, %s 1, %s %s", safe, bad, t, t, b.name);
        b.name = safe;
      }
    }
    opcode =
        op == TOKEN_SLASH ? (sign ? "sdiv" : "udiv") : (sign ? "srem" : "urem");
    break;
  }
  case TOKEN_SHL: {
    const char *back = temp(ir), *lost = temp(ir);
    emit(ir, "  %s = shl %s %s, %s", r, t, a.name, b.name);
    emit(ir, "  %s = %s %s %s, %s", back, sign ? "ashr" : "lshr", t, r, b.name);
    emit(ir, "  %s = icmp ne %s %s, %s", lost, t, back, a.name);
    guard(ir, lost);
    return (Value){type, r};
  }
  case TOKEN_SHR:
    opcode = sign ? "ashr" : "lshr";
    break;
  case TOKEN_AMP:
    opcode = "and";
    break;
  case TOKEN_PIPE:
    opcode = "or";
    break;
  case TOKEN_CARET:
    opcode = "xor";
    break;
  case TOKEN_EQ_EQ:
    opcode = "icmp eq";
    break;
  case TOKEN_BANG_EQ:
    opcode = "icmp ne";
    break;
  case TOKEN_LT:
    opcode = sign ? "icmp slt" : "icmp ult";
    break;
  case TOKEN_LT_EQ:
    opcode = sign ? "icmp sle" : "icmp ule";
    break;
  case TOKEN_GT:
    opcode = sign ? "icmp sgt" : "icmp ugt";
    break;
  case TOKEN_GT_EQ:
    opcode = sign ? "icmp sge" : "icmp uge";
    break;
  default:
    unsupported(ir, n, "unsupported native binary operator");
  }
  emit(ir, "  %s = %s %s %s, %s", r, opcode, t, a.name, b.name);
  return (Value){n->resolved_type, r};
}

static Value branch_value(IR *ir, AstNode *n, Type *type) {
  Local *outer = ir->locals;
  if (n && n->kind == AST_BLOCK)
    n = n->as.block.statements;
  if (!n)
    unsupported(ir, n, "empty value branch");
  for (; n->next; n = n->next) {
    statement(ir, n);
    if (ir->done)
      unsupported(ir, n, "early termination of value branch");
  }
  Value v = contextual_value(ir, n, type);
  ir->locals = outer;
  return v;
}

static Value if_value(IR *ir, AstNode *n) {
  Value cond = expression(ir, n->as.if_stmt.condition);
  const char *yes = label(ir), *no = label(ir), *end = label(ir);
  branch(ir, cond.name, yes, no);
  start(ir, yes);
  Value left = branch_value(ir, n->as.if_stmt.then_branch, n->resolved_type);
  const char *from_left = ir->block;
  jump(ir, end);
  start(ir, no);
  Value right = branch_value(ir, n->as.if_stmt.else_branch, n->resolved_type);
  const char *from_right = ir->block;
  jump(ir, end);
  start(ir, end);
  const char *r = temp(ir);
  emit(ir, "  %s = phi %s [ %s, %%%s ], [ %s, %%%s ]", r,
       ty(ir, n->resolved_type), left.name, from_left, right.name, from_right);
  return (Value){n->resolved_type, r};
}

static void print_value(IR *ir, AstNode *n) {
  Value v = expression(ir, n);
  if (primitive(v.type, "str")) {
    emit(ir, "  call void @vy.write(%%str %s)", v.name);
  } else if (primitive(v.type, "bool")) {
    const char *r = temp(ir);
    emit(ir, "  %s = select i1 %s, ptr @vy.true, ptr @vy.false", r, v.name);
    emit(ir, "  call i32 (ptr, ...) @printf(ptr @vy.s, ptr %s)", r);
  } else if (type_is_integer(v.type)) {
    const char *spec = type_is_signed_int(v.type) ? "d" : "u";
    v = cast(ir, n, v, ir->types->type_u64);
    emit(ir, "  call i32 (ptr, ...) @printf(ptr @vy.%s, i64 %s)", spec, v.name);
  } else
    unsupported(ir, n, "unsupported native print argument");
}

static Value call(IR *ir, AstNode *n) {
  AstNode *callee = n->as.call.callee;
  if (callee->kind == AST_IDENTIFIER &&
      !strcmp(callee->as.identifier.name, "print")) {
    for (AstNode *a = n->as.call.args; a; a = a->next)
      print_value(ir, a);
    emit(ir, "  call i32 @putchar(i32 10)");
    return (Value){ir->types->type_void, NULL};
  }
  Fn *fn = ir->functions;
  while (fn && fn->decl != callee->resolved_decl)
    fn = fn->next;
  if (!fn || fn->decl->as.func_decl.is_main)
    unsupported(ir, n, "only direct Vyrun calls are supported");
  FunctionType ft = fn->decl->resolved_type->as.function;
  AstNode *arg = n->as.call.args;
  Value *args = allocate(ir, sizeof(Value) * (size_t)(ft.param_count + 1));
  for (int i = 0; i < ft.param_count; ++i) {
    if (!arg || arg->kind == AST_NAMED_ARG)
      unsupported(ir, n, "expected positional arguments");
    args[i] = contextual_value(ir, arg, ft.params[i]);
    arg = arg->next;
  }
  if (arg)
    unsupported(ir, n, "too many arguments");
  const char *r = primitive(ft.ret, "void") ? NULL : temp(ir);
  const char *line = fmt(ir, "  %scall %s @%s(", r ? fmt(ir, "%s = ", r) : "",
                         ty(ir, ft.ret), fn->name);
  for (int i = 0; i < ft.param_count; ++i)
    line = fmt(ir, "%s%s%s %s", line, i ? ", " : "", ty(ir, ft.params[i]),
               args[i].name);
  emit(ir, "%s)", line);
  return (Value){ft.ret, r};
}

static Value expression(IR *ir, AstNode *n) {
  if (!n)
    unsupported(ir, n, "missing expression");
  Type *type = n->resolved_type;
  switch (n->kind) {
  case AST_INT_LITERAL: {
    /* Type checking defaults unsuffixed tokens to i32. Keep every bit
     * until the enclosing assignment, call or operator supplies a type. */
    unsigned long long magnitude = n->as.int_literal.value;
    if (magnitude > INT64_MAX)
      type = ir->types->type_u64;
    else if (magnitude > INT32_MAX)
      type = ir->types->type_i64;
    return (Value){type, fmt(ir, "%llu", magnitude)};
  }
  case AST_BOOL_LITERAL:
    return (Value){ir->types->type_bool,
                   n->as.bool_literal.value ? "true" : "false"};
  case AST_STRING_LITERAL: {
    size_t len = n->as.string_literal.length;
    const char *p = fmt(ir, "@vy.text%u", ++ir->strings);
    /* Definitions are queued separately since the entry block is open. */
    char *bytes = allocate(ir, len * 3 + 1);
    static const char hex[] = "0123456789ABCDEF";
    for (size_t i = 0; i < len; i++) {
      unsigned char c = (unsigned char)n->as.string_literal.value[i];
      bytes[3 * i] = '\\';
      bytes[3 * i + 1] = hex[c >> 4];
      bytes[3 * i + 2] = hex[c & 15];
    }
    Line *g = allocate(ir, sizeof(*g));
    g->text = fmt(ir, "%s = private unnamed_addr constant [%zu x i8] c\"%s\"",
                  p, len, bytes);
    g->next = ir->globals;
    ir->globals = g;
    return (Value){type, fmt(ir, "{ ptr %s, i64 %zu }", p, len)};
  }
  case AST_IDENTIFIER:
  case AST_INDEX_EXPR:
    return read_slot(ir, place(ir, n));
  case AST_BINARY_EXPR:
    return binary(ir, n);
  case AST_IF_STMT:
    return if_value(ir, n);
  case AST_CALL_EXPR:
    return call(ir, n);
  case AST_CAST_EXPR:
    return cast(ir, n, expression(ir, n->as.cast.expr), type);
  case AST_UNARY_EXPR: {
    Value v = expression(ir, n->as.unary.expr);
    if (!bits(v.type))
      unsupported(ir, n, "unsupported unary operand");
    if (n->as.unary.op == TOKEN_MINUS) {
      if (n->as.unary.expr->kind == AST_INT_LITERAL)
        return (Value){bits(v.type) > 32 ? ir->types->type_i64 : type,
                       fmt(ir, "-%s", v.name)};
      return checked(ir, "sub", (Value){v.type, "0"}, v);
    }
    if (n->as.unary.op != TOKEN_BANG && n->as.unary.op != TOKEN_TILDE)
      unsupported(ir, n, "unsupported native unary operator");
    const char *r = temp(ir);
    emit(ir, "  %s = xor %s %s, -1", r, ty(ir, v.type), v.name);
    return (Value){v.type, r};
  }
  case AST_ARRAY_LITERAL:
    return contextual_value(ir, n, type);
  default:
    unsupported(ir, n, "unsupported native expression");
  }
}

static void loop_body(IR *ir, AstNode *n, const char *stop, const char *step) {
  const char *saved_stop = ir->stop, *saved_step = ir->step;
  ir->stop = stop;
  ir->step = step;
  statement(ir, n);
  ir->stop = saved_stop;
  ir->step = saved_step;
  jump(ir, step);
}

static void for_loop(IR *ir, AstNode *n) {
  AstNode *it = n->as.for_stmt.iter;
  if (n->as.for_stmt.cap_kind != CAPTURE_VALUE &&
      n->as.for_stmt.cap_kind != CAPTURE_INDEXED)
    unsupported(ir, n, "only by-value iteration is supported");
  Local *outer = ir->locals;
  bool range = it->kind == AST_RANGE_EXPR;
  bool inclusive = range && it->as.range_expr.inclusive;
  Value lo, hi, array = {0};
  Type *counter = range ? it->resolved_type : ir->types->type_usize;
  Type *element = counter;
  if (range) {
    lo = cast(ir, it, expression(ir, it->as.range_expr.start), counter);
    hi = cast(ir, it, expression(ir, it->as.range_expr.end), counter);
  } else {
    array = place(ir, it);
    if (array.type->kind != TY_ARRAY)
      unsupported(ir, it, "only fixed arrays and ranges can be iterated");
    element = array.type->as.array.inner;
    lo = (Value){counter, "0"};
    hi = (Value){counter, fmt(ir, "%zu", array.type->as.array.size)};
  }
  Value index = slot(ir, n, "", counter);
  Value capture = slot(ir, n, n->as.for_stmt.cap_value, element);
  Value position = {0};
  if (n->as.for_stmt.cap_index)
    position = slot(ir, n, n->as.for_stmt.cap_index, ir->types->type_usize);
  store(ir, n, index, lo);
  const char *test = label(ir), *body = label(ir), *step = label(ir),
             *end = label(ir);
  jump(ir, test);
  start(ir, test);
  Value i = read_slot(ir, index);
  const char *pred = temp(ir);
  emit(ir, "  %s = icmp %s%s %s %s, %s", pred,
       type_is_signed_int(counter) ? "s" : "u", inclusive ? "le" : "lt",
       ty(ir, counter), i.name, hi.name);
  branch(ir, pred, body, end);
  start(ir, body);
  Value item = i;
  if (!range) {
    const char *ptr = temp(ir);
    emit(ir, "  %s = getelementptr %s, ptr %s, i64 0, i64 %s", ptr,
         ty(ir, array.type), array.name, i.name);
    item = read_slot(ir, (Value){element, ptr});
  }
  if (position.type) {
    Value pos = i;
    if (range) {
      const char *delta = temp(ir);
      emit(ir, "  %s = sub %s %s, %s", delta, ty(ir, counter), i.name, lo.name);
      const char *wide = delta;
      if (bits(counter) < 64) {
        wide = temp(ir);
        emit(ir, "  %s = zext %s %s to i64", wide, ty(ir, counter), delta);
      }
      pos = (Value){ir->types->type_usize, wide};
    }
    store(ir, n, position, pos);
  }
  store(ir, n, capture, item);
  loop_body(ir, n->as.for_stmt.body, end, step);
  start(ir, step);
  if (inclusive) {
    const char *at_end = temp(ir), *next = label(ir);
    emit(ir, "  %s = icmp eq %s %s, %s", at_end, ty(ir, counter), i.name,
         hi.name);
    branch(ir, at_end, end, next);
    start(ir, next);
  }
  const char *next = temp(ir);
  emit(ir, "  %s = add %s %s, 1", next, ty(ir, counter), i.name);
  store(ir, n, index, (Value){counter, next});
  jump(ir, test);
  start(ir, end);
  ir->locals = outer;
}

static void statement(IR *ir, AstNode *n) {
  if (!n || ir->done)
    return;
  switch (n->kind) {
  case AST_BLOCK: {
    Local *outer = ir->locals;
    for (AstNode *s = n->as.block.statements; s && !ir->done; s = s->next)
      statement(ir, s);
    ir->locals = outer;
    break;
  }
  case AST_VAR_DECL: {
    if (n->as.var_decl.is_volatile || n->as.var_decl.attrs)
      unsupported(ir, n, "volatile or attributed storage");
    Type *t = n->resolved_type;
    Value v = n->as.var_decl.init ? contextual_value(ir, n->as.var_decl.init, t)
                                  : (Value){t, "zeroinitializer"};
    Value p = slot(ir, n, n->as.var_decl.name, t);
    store(ir, n, p, v);
    break;
  }
  case AST_ASSIGN: {
    Value p = place(ir, n->as.assign.target);
    Value v = contextual_value(ir, n->as.assign.value, p.type);
    store(ir, n, p, v);
    break;
  }
  case AST_IF_STMT: {
    Value cond = expression(ir, n->as.if_stmt.condition);
    const char *yes = label(ir), *no = label(ir), *end = label(ir);
    branch(ir, cond.name, yes, no);
    start(ir, yes);
    statement(ir, n->as.if_stmt.then_branch);
    jump(ir, end);
    start(ir, no);
    statement(ir, n->as.if_stmt.else_branch);
    jump(ir, end);
    start(ir, end);
    break;
  }
  case AST_FOR_STMT:
    for_loop(ir, n);
    break;
  case AST_WHILE_STMT:
  case AST_LOOP_STMT: {
    const char *test = label(ir), *body = label(ir), *end = label(ir);
    jump(ir, test);
    start(ir, test);
    if (n->kind == AST_WHILE_STMT) {
      Value cond = expression(ir, n->as.while_stmt.condition);
      branch(ir, cond.name, body, end);
    } else
      jump(ir, body);
    start(ir, body);
    loop_body(ir,
              n->kind == AST_WHILE_STMT ? n->as.while_stmt.body
                                        : n->as.loop_stmt.body,
              end, test);
    start(ir, end);
    break;
  }
  case AST_CONTINUE_STMT:
    jump(ir, ir->step);
    break;
  case AST_BREAK_STMT:
    jump(ir, ir->stop);
    break;
  case AST_RETURN_STMT:
    if (n->as.return_stmt.value) {
      if (!ir->result.type)
        unsupported(ir, n, "unexpected return value");
      store(ir, n, ir->result,
            contextual_value(ir, n->as.return_stmt.value, ir->result.type));
    }
    jump(ir, "exit");
    break;
  default:
    (void)expression(ir, n);
    break;
  }
}

static void collect(IR *ir, AstNode *n) {
  for (; n; n = n->next) {
    if (n->kind == AST_MOD_DECL) {
      collect(ir, n->as.mod_decl.declarations);
    } else if (n->kind == AST_FUNC_DECL && n->codegen_reachable) {
      if (!n->as.func_decl.body || !n->resolved_type ||
          n->resolved_type->kind != TY_FUNCTION)
        unsupported(ir, n, "missing function definition");
      for (Attr *a = n->as.func_decl.attrs; a; a = a->next)
        if (strcmp(a->name, "cfg"))
          unsupported(ir, n, "unsupported native function attribute");
      Fn *fn = allocate(ir, sizeof(*fn));
      fn->decl = n;
      fn->name = n->as.func_decl.is_main
                     ? "main"
                     : fmt(ir, "vy.%u.%s", ++ir->serial, n->as.func_decl.name);
      fn->next = ir->functions;
      ir->functions = fn;
    } else if (n->kind == AST_VAR_DECL || n->kind == AST_ASSIGN) {
      unsupported(ir, n, "module initialization needs the C backend");
    }
  }
}

static void function(IR *ir, Fn *fn) {
  AstNode *d = fn->decl;
  Type *ret = d->resolved_type->as.function.ret;
  ir->main = d->as.func_decl.is_main;
  ir->done = false;
  ir->locals = NULL;
  ir->result = (Value){0};
  ir->body = NULL;
  ir->tail = &ir->body;
  ir->block = "entry";
  fprintf(ir->out, "\ndefine %s%s @%s(", ir->main ? "" : "internal ",
          ir->main ? "i32" : ty(ir, ret), fn->name);
  int i = 0;
  for (AstNode *p = d->as.func_decl.params; p; p = p->next) {
    fprintf(ir->out, "%s%s %%arg%d", i ? ", " : "", ty(ir, p->resolved_type),
            i);
    ++i;
  }
  fputs(") {\nentry:\n", ir->out);
  i = 0;
  for (AstNode *p = d->as.func_decl.params; p; p = p->next) {
    Value s = slot(ir, p, p->as.param.name, p->resolved_type);
    store(ir, p, s, (Value){s.type, fmt(ir, "%%arg%d", i++)});
  }
  if (d->as.func_decl.ret_name) {
    ir->result = slot(ir, d, d->as.func_decl.ret_name, ret);
    store(ir, d, ir->result, (Value){ret, "zeroinitializer"});
  }
  statement(ir, d->as.func_decl.body);
  jump(ir, "exit");
  start(ir, "exit");
  if (ir->main)
    emit(ir, "  ret i32 0");
  else if (ir->result.type) {
    Value out = read_slot(ir, ir->result);
    emit(ir, "  ret %s %s", ty(ir, ret), out.name);
  } else
    emit(ir, "  ret void");
  emit(ir, "trap:");
  emit(ir, "  call i32 @puts(ptr @vy.trap)");
  emit(ir, "  call void @exit(i32 101)");
  emit(ir, "  unreachable");
  for (Line *s = ir->body; s; s = s->next)
    fprintf(ir->out, "%s\n", s->text);
  fputs("}\n", ir->out);
}

static void prelude(FILE *out) {
  fputs("%str = type { ptr, i64 }\n"
        "@vy.d = private constant [5 x i8] c\"%lld\\00\"\n"
        "@vy.u = private constant [5 x i8] c\"%llu\\00\"\n"
        "@vy.s = private constant [3 x i8] c\"%s\\00\"\n"
        "@vy.true = private constant [5 x i8] c\"true\\00\"\n"
        "@vy.false = private constant [6 x i8] c\"false\\00\"\n"
        "@vy.trap = private constant [11 x i8] c\"Vyrun trap\\00\"\n"
        "declare i32 @putchar(i32)\n"
        "declare i32 @printf(ptr, ...)\n"
        "declare i32 @puts(ptr)\n"
        "declare void @exit(i32) noreturn\n"
        "define internal void @vy.write(%str %s) {\n"
        "entry:\n"
        "  %data = extractvalue %str %s, 0\n"
        "  %n = extractvalue %str %s, 1\n"
        "  br label %test\n"
        "test:\n"
        "  %i = phi i64 [ 0, %entry ], [ %next, %body ]\n"
        "  %done = icmp eq i64 %i, %n\n"
        "  br i1 %done, label %end, label %body\n"
        "body:\n"
        "  %p = getelementptr i8, ptr %data, i64 %i\n"
        "  %byte = load i8, ptr %p\n"
        "  %c = zext i8 %byte to i32\n"
        "  call i32 @putchar(i32 %c)\n"
        "  %next = add i64 %i, 1\n"
        "  br label %test\n"
        "end:\n"
        "  ret void\n}\n",
        out);
  const char *ops[] = {"sadd", "uadd", "ssub", "usub", "smul", "umul"};
  for (unsigned bits = 8; bits <= 64; bits *= 2)
    for (unsigned i = 0; i < sizeof ops / sizeof ops[0]; ++i)
      fprintf(out, "declare { i%u, i1 } @llvm.%s.with.overflow.i%u(i%u, i%u)\n",
              bits, ops[i], bits, bits, bits);
}

bool native_emit_ir(FILE *out, AstNode *program, TypeContext *types,
                    const RunesTarget *target) {
  IR ir = {.out = out, .arena = types->arena, .types = types};
  if (setjmp(ir.error))
    return false;
  if (!target->hosted)
    unsupported(&ir, NULL, "native builds currently need a hosted target");
  collect(&ir, program->as.program.declarations);
  bool main = false;
  for (Fn *fn = ir.functions; fn; fn = fn->next)
    main |= fn->decl->as.func_decl.is_main;
  if (!main)
    unsupported(&ir, NULL, "native executable requires a root main");
  fprintf(out, "; Vyrun native backend\ntarget triple = \"%s\"\n",
          runes_target_llvm_triple(target));
  prelude(out);
  for (Fn *fn = ir.functions; fn; fn = fn->next)
    function(&ir, fn);
  for (Line *g = ir.globals; g; g = g->next)
    fprintf(out, "%s\n", g->text);
  return !ferror(out);
}
