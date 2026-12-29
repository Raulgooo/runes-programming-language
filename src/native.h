#ifndef VYRUN_NATIVE_H
#define VYRUN_NATIVE_H

#include "ast.h"
#include "target.h"
#include "types.h"
#include <stdio.h>

/* Lower the checked, specialized tree directly to LLVM IR. The bootstrap
 * compiler itself remains C11 and never links LLVM. */
bool native_emit_ir(FILE *out, AstNode *program, TypeContext *types,
                    const RunesTarget *target);

#endif
