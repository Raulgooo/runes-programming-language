CC = gcc
CFLAGS = -Isrc -std=c11 -Wall -Wextra -g

PLATFORM_SRCS =
ifeq ($(shell uname -s):$(shell uname -m),Linux:x86_64)
PLATFORM_SRCS += src/platform/linux/x86_64/syscall.S
else
PLATFORM_SRCS += src/platform/unsupported/linux_syscall.c
endif
RUNTIME_SRCS = src/runtime.c src/utils/arena.c $(PLATFORM_SRCS)

CORE_SRCS = src/lexer.c src/parser.c src/ast.c src/monomorphize.c src/project.c src/target.c src/reachability.c src/utils/arena.c src/utils/strtab.c src/tools/ast_print.c src/symbol_table.c src/resolver.c src/types.c src/typecheck.c src/codegen.c src/native.c
MAIN_SRC = src/main.c
TARGET = runes
LSP_TARGET = runes-lsp
LSP_SRCS = src/lsp/main.c src/lexer.c src/parser.c src/ast.c src/utils/arena.c src/utils/strtab.c

all: $(TARGET) $(LSP_TARGET)

guide:
	@printf '%s\n' 'See docs/language-guide.md'

install-zed:
	bash editors/zed/install.bash
	bash editors/zed/install-icons.bash

$(TARGET): $(CORE_SRCS) $(MAIN_SRC) $(wildcard src/*.h src/utils/*.h) Makefile
	$(CC) $(CFLAGS) $(CORE_SRCS) $(MAIN_SRC) -o $(TARGET)

$(LSP_TARGET): $(LSP_SRCS)
	$(CC) $(CFLAGS) $(LSP_SRCS) -o $(LSP_TARGET)

LEXER_TEST = /tmp/runes_lexer_test
PARSER_TEST = /tmp/runes_parser_test
ARENA_TEST = /tmp/runes_arena_test
RUNTIME_TEST = /tmp/runes_runtime_test
FUZZ_FRONTEND = /tmp/runes_fuzz_frontend
FUZZ_SRCS = src/tests/fuzz_frontend.c src/lexer.c src/parser.c src/ast.c src/monomorphize.c src/utils/arena.c src/utils/strtab.c src/symbol_table.c src/resolver.c src/types.c src/typecheck.c src/codegen.c

test-unit: $(TARGET)
	$(CC) $(CFLAGS) src/tests/arena_test.c src/utils/arena.c -o $(ARENA_TEST)
	$(ARENA_TEST)
	$(CC) $(CFLAGS) src/tests/runtime_test.c $(RUNTIME_SRCS) -o $(RUNTIME_TEST)
	$(RUNTIME_TEST)
	$(CC) $(CFLAGS) src/tests/lexer_test.c src/lexer.c src/utils/arena.c src/utils/strtab.c -o $(LEXER_TEST)
	$(LEXER_TEST)
	$(CC) $(CFLAGS) src/tests/parser_test.c src/lexer.c src/parser.c src/ast.c src/utils/arena.c src/utils/strtab.c -o $(PARSER_TEST)
	$(PARSER_TEST)

test-lsp: $(LSP_TARGET)
	python3 src/tests/lsp_test.py ./$(LSP_TARGET)

test-core: $(TARGET)
	./$(TARGET) src/tests/samples/core_print_builtin.runes --emit-c /tmp/runes_core_print.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_print.c $(RUNTIME_SRCS) -o /tmp/runes_core_print
	/tmp/runes_core_print | grep -E '^value423\.5truex0x[0-9a-fA-F]+$$'
	./$(TARGET) src/tests/samples/core_variant_payloads.runes
	./$(TARGET) src/tests/samples/core_bitwise.runes
	./$(TARGET) src/tests/samples/core_void_pointer.runes
	./$(TARGET) src/tests/samples/core_modules.runes
	./$(TARGET) src/tests/samples/core_use_import.runes
	./$(TARGET) src/tests/samples/core_inferred_scope.runes
	./$(TARGET) src/tests/samples/core_codegen_forward.runes --emit-c /tmp/runes_core_forward.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_forward.c $(RUNTIME_SRCS) -o /tmp/runes_core_forward
	/tmp/runes_core_forward
	./$(TARGET) src/tests/samples/core_codegen_control.runes --emit-c /tmp/runes_core_control.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_control.c $(RUNTIME_SRCS) -o /tmp/runes_core_control
	@test "$$(/tmp/runes_core_control)" = "23"
	./$(TARGET) src/tests/samples/core_codegen_struct.runes --emit-c /tmp/runes_core_struct.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_struct.c $(RUNTIME_SRCS) -o /tmp/runes_core_struct
	@test "$$(/tmp/runes_core_struct)" = "43"
	./$(TARGET) src/tests/samples/core_codegen_inference.runes --emit-c /tmp/runes_core_inference.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_inference.c $(RUNTIME_SRCS) -o /tmp/runes_core_inference
	@test "$$(/tmp/runes_core_inference)" = "42"
	./$(TARGET) src/tests/samples/core_codegen_array_copy.runes --emit-c /tmp/runes_core_array_copy.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_array_copy.c $(RUNTIME_SRCS) -o /tmp/runes_core_array_copy
	@test "$$(/tmp/runes_core_array_copy)" = "60"
	./$(TARGET) src/tests/samples/core_codegen_extern.runes --emit-c /tmp/runes_core_extern.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_extern.c $(RUNTIME_SRCS) -o /tmp/runes_core_extern
	@test "$$(/tmp/runes_core_extern)" = "42"
	./$(TARGET) src/tests/samples/core_codegen_globals.runes --emit-c /tmp/runes_core_globals.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_globals.c $(RUNTIME_SRCS) -o /tmp/runes_core_globals
	@test "$$(/tmp/runes_core_globals)" = "42"
	./$(TARGET) src/tests/samples/core_codegen_public_constants.runes --emit-c /tmp/runes_core_public_constants.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_public_constants.c $(RUNTIME_SRCS) -o /tmp/runes_core_public_constants
	@test "$$(/tmp/runes_core_public_constants)" = "42 42 255"
	./$(TARGET) --target x86_64-unknown-linux-gnu src/tests/samples/core_codegen_cfg.runes --emit-c /tmp/runes_core_cfg_linux.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_cfg_linux.c $(RUNTIME_SRCS) -o /tmp/runes_core_cfg_linux
	@test "$$(/tmp/runes_core_cfg_linux)" = "10 1 false"
	./$(TARGET) --target x86_64-unknown-runes-none src/tests/samples/core_codegen_cfg.runes --emit-c /tmp/runes_core_cfg_runes.c
	@! grep -Fq 'runes_runtime_init();' /tmp/runes_core_cfg_runes.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_cfg_runes.c $(RUNTIME_SRCS) -o /tmp/runes_core_cfg_runes
	@test "$$(/tmp/runes_core_cfg_runes)" = "20 2 true"
	./$(TARGET) --target x86_64-unknown-linux-gnu src/tests/samples/core_codegen_cfg_skips_module.runes --emit-c /tmp/runes_core_cfg_skips_module.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_cfg_skips_module.c $(RUNTIME_SRCS) -o /tmp/runes_core_cfg_skips_module
	@test "$$(/tmp/runes_core_cfg_skips_module)" = "cfg skipped missing module"
	./$(TARGET) src/tests/samples/core_codegen_reachability.runes --emit-c /tmp/runes_core_reachability.c
	@! grep -q 'runes_test_unreachable_external' /tmp/runes_core_reachability.c
	@! grep -q 'also_unused' /tmp/runes_core_reachability.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_reachability.c src/runtime.c src/utils/arena.c -o /tmp/runes_core_reachability
	@test "$$(/tmp/runes_core_reachability)" = "42"
	./$(TARGET) src/tests/samples/core_codegen_const_pointer_ffi.runes --emit-c /tmp/runes_core_const_pointer_ffi.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_const_pointer_ffi.c src/tests/fixtures/const_pointer_ffi.c $(RUNTIME_SRCS) -o /tmp/runes_core_const_pointer_ffi
	@test "$$(/tmp/runes_core_const_pointer_ffi)" = "42 65"
	./$(TARGET) src/tests/samples/core_codegen_defer.runes --emit-c /tmp/runes_core_defer.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_defer.c $(RUNTIME_SRCS) -o /tmp/runes_core_defer
	@test "$$(/tmp/runes_core_defer)" = "$$(printf 'C\nB\nA\n7|C\nB\nA\n8|\nL\nE\nP\n-1')"
	./$(TARGET) src/tests/samples/core_codegen_variants.runes --emit-c /tmp/runes_core_variants.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_variants.c $(RUNTIME_SRCS) -o /tmp/runes_core_variants
	@test "$$(/tmp/runes_core_variants)" = "$$(printf '0 7 60\n10 20 30')"
	./$(TARGET) src/tests/samples/core_codegen_errors.runes --emit-c /tmp/runes_core_errors.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_errors.c $(RUNTIME_SRCS) -o /tmp/runes_core_errors
	@/tmp/runes_core_errors > /tmp/runes_core_errors.out
	@sed -n '1p' /tmp/runes_core_errors.out | grep -Fxq '10 -1 -1'
	@sed -n '2p' /tmp/runes_core_errors.out | grep -Eq '^error [0-9]+$$'
	@sed -n '3p' /tmp/runes_core_errors.out | grep -Fxq '3 -2'
	@test "$$(wc -l < /tmp/runes_core_errors.out)" -eq 3
	./$(TARGET) src/tests/samples/core_codegen_methods.runes --emit-c /tmp/runes_core_methods.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_methods.c $(RUNTIME_SRCS) -o /tmp/runes_core_methods
	@test "$$(/tmp/runes_core_methods)" = "17 17"
	./$(TARGET) src/tests/samples/core_codegen_std_option.runes --emit-c /tmp/runes_core_std_option.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_option.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_option
	@test "$$(/tmp/runes_core_std_option)" = "true false false true 21 7 21 -1 42 true true"
	./$(TARGET) src/tests/samples/core_codegen_std_result.runes --emit-c /tmp/runes_core_std_result.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_result.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_result
	@test "$$(/tmp/runes_core_std_result)" = "true false false true 5 42 7 21 12 99 64 8 true true true"
	./$(TARGET) src/tests/samples/core_codegen_associated_methods.runes --emit-c /tmp/runes_core_associated_methods.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_associated_methods.c $(RUNTIME_SRCS) -o /tmp/runes_core_associated_methods
	@test "$$(/tmp/runes_core_associated_methods)" = "41 42 43 99 10 20 30 1 1 2"
	@grep -Eq "__runes_realm_method_7_current__.*__dynamic" /tmp/runes_core_associated_methods.c
	@grep -Eq "__runes_realm_method_7_current__.*__regional" /tmp/runes_core_associated_methods.c
	@grep -Eq "__runes_realm_method_7_current__.*__gc" /tmp/runes_core_associated_methods.c
	./$(TARGET) src/tests/samples/core_codegen_std_vec.runes --emit-c /tmp/runes_core_std_vec.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_vec.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_vec
	@test "$$(/tmp/runes_core_std_vec)" = "true true true true true true"
	@grep -Fq "runes_storage_try_resize_dynamic" /tmp/runes_core_std_vec.c
	@grep -Fq "runes_storage_try_resize_regional" /tmp/runes_core_std_vec.c
	@grep -Fq "runes_storage_try_resize_gc" /tmp/runes_core_std_vec.c
	@grep -Eq "__runes_gen_10_push_owned__.*__realm_dynamic" /tmp/runes_core_std_vec.c
	@grep -Eq "__runes_gen_10_push_owned__.*__realm_regional" /tmp/runes_core_std_vec.c
	@grep -Eq "__runes_gen_10_push_owned__.*__realm_gc" /tmp/runes_core_std_vec.c
	@grep -Fq "RunesSliceElement_ptr_runes_D4_Cell" /tmp/runes_core_std_vec.c
	./$(TARGET) src/tests/samples/core_codegen_std_text.runes --emit-c /tmp/runes_core_std_text.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_text.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_text
	@test "$$(/tmp/runes_core_std_text)" = "true true true true true true true"
	@if grep -E 'runes_(alloc|alloc_typed|raw_alloc|raw_alloc_aligned|gc_alloc)\(' /tmp/runes_core_std_text.c | grep -v '^extern ' >/dev/null; then \
		echo 'std.text unexpectedly allocated'; exit 1; \
	fi
	@grep -Fq "runes_D3_stdD4_textD9_TextSplit" /tmp/runes_core_std_text.c
	@grep -Fq "Option__n9_TextSplit" /tmp/runes_core_std_text.c
	./$(TARGET) src/tests/samples/core_codegen_std_text_edges.runes --emit-c /tmp/runes_core_std_text_edges.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_text_edges.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_text_edges
	@test "$$(/tmp/runes_core_std_text_edges)" = "true true true true true true"
	./$(TARGET) src/tests/samples/core_codegen_std_text_external.runes --emit-c /tmp/runes_core_std_text_external.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_text_external.c src/tests/fixtures/text_external_utf8.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_text_external
	@test "$$(/tmp/runes_core_std_text_external)" = "true true"
	./$(TARGET) src/tests/samples/core_codegen_std_string.runes --emit-c /tmp/runes_core_std_string.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_string.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_string
	@test "$$(/tmp/runes_core_std_string)" = "true"
	./$(TARGET) src/tests/samples/core_codegen_std_string_realms.runes --emit-c /tmp/runes_core_std_string_realms.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_string_realms.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_string_realms
	@test "$$(/tmp/runes_core_std_string_realms)" = "true true true"
	@grep -Fq "runes_storage_try_resize_dynamic" /tmp/runes_core_std_string_realms.c
	@grep -Fq "runes_storage_try_resize_regional" /tmp/runes_core_std_string_realms.c
	@grep -Fq "runes_storage_try_resize_gc" /tmp/runes_core_std_string_realms.c
	@grep -Eq "__runes_realm_method_13_with_capacity__.*__dynamic" /tmp/runes_core_std_string_realms.c
	@grep -Eq "__runes_realm_method_13_with_capacity__.*__regional" /tmp/runes_core_std_string_realms.c
	@grep -Eq "__runes_realm_method_8_from_str__.*__gc" /tmp/runes_core_std_string_realms.c
	./$(TARGET) src/tests/samples/core_codegen_std_string_failures.runes --emit-c /tmp/runes_core_std_string_failures.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_string_failures.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_string_failures
	@test "$$(/tmp/runes_core_std_string_failures)" = "true true true true"
	./$(TARGET) src/tests/samples/core_codegen_std_format_integer.runes --emit-c /tmp/runes_core_std_format_integer.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_format_integer.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_format_integer
	@test "$$(/tmp/runes_core_std_format_integer)" = "true"
	./$(TARGET) src/tests/samples/core_codegen_std_format_text.runes --emit-c /tmp/runes_core_std_format_text.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_format_text.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_format_text
	@test "$$(/tmp/runes_core_std_format_text)" = "true"
	./$(TARGET) src/tests/samples/core_codegen_std_format_realms.runes --emit-c /tmp/runes_core_std_format_realms.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_format_realms.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_format_realms
	@test "$$(/tmp/runes_core_std_format_realms)" = "true true true"
	@grep -Fq "runes_storage_try_resize_dynamic" /tmp/runes_core_std_format_realms.c
	@grep -Fq "runes_storage_try_resize_regional" /tmp/runes_core_std_format_realms.c
	@grep -Fq "runes_storage_try_resize_gc" /tmp/runes_core_std_format_realms.c
	./$(TARGET) src/tests/samples/core_codegen_std_format_failures.runes --emit-c /tmp/runes_core_std_format_failures.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_format_failures.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_format_failures
	@test "$$(/tmp/runes_core_std_format_failures)" = "true true true"
	./$(TARGET) src/tests/samples/core_codegen_std_format_fixed_noalloc.runes --emit-c /tmp/runes_core_std_format_fixed_noalloc.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_format_fixed_noalloc.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_format_fixed_noalloc
	@if grep -E 'runes_storage_try_(allocate|resize)_' /tmp/runes_core_std_format_fixed_noalloc.c | grep -v '^extern ' >/dev/null; then \
		echo 'fixed-buffer formatting unexpectedly allocated'; exit 1; \
	fi
	./$(TARGET) src/tests/samples/core_codegen_std_format_writer.runes --emit-c /tmp/runes_core_std_format_writer.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_format_writer.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_format_writer
	@test "$$(/tmp/runes_core_std_format_writer)" = "true"
	python3 src/tests/format_differential_test.py ./$(TARGET)
	./$(TARGET) src/tests/samples/core_codegen_std_parse.runes --emit-c /tmp/runes_core_std_parse.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_parse.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_parse
	@test "$$(/tmp/runes_core_std_parse)" = "true"
	./$(TARGET) src/tests/samples/core_codegen_std_parse_failures.runes --emit-c /tmp/runes_core_std_parse_failures.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_parse_failures.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_parse_failures
	@test "$$(/tmp/runes_core_std_parse_failures)" = "true"
	./$(TARGET) src/tests/samples/core_codegen_std_parse_realms.runes --emit-c /tmp/runes_core_std_parse_realms.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_parse_realms.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_parse_realms
	@test "$$(/tmp/runes_core_std_parse_realms)" = "true true true"
	@if grep -E 'runes_(alloc|alloc_typed|raw_alloc|raw_alloc_aligned|gc_alloc|storage_try_allocate|storage_try_resize)\(' /tmp/runes_core_std_parse_realms.c | grep -v '^extern ' >/dev/null; then \
		echo 'std.parse unexpectedly allocated'; exit 1; \
	fi
	python3 src/tests/parse_differential_test.py ./$(TARGET)
	./$(TARGET) src/tests/samples/core_codegen_std_io_readers.runes --emit-c /tmp/runes_core_std_io_readers.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_io_readers.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_io_readers
	@test "$$(/tmp/runes_core_std_io_readers)" = "true"
	./$(TARGET) src/tests/samples/core_codegen_std_io_buffered_writer.runes --emit-c /tmp/runes_core_std_io_buffered_writer.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_io_buffered_writer.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_io_buffered_writer
	@test "$$(/tmp/runes_core_std_io_buffered_writer)" = "true"
	./$(TARGET) src/tests/samples/core_codegen_std_io_realms.runes --emit-c /tmp/runes_core_std_io_realms.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_io_realms.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_io_realms
	@test "$$(/tmp/runes_core_std_io_realms)" = "true true true"
	@grep -Fq 'read_line_from__n51___runes_gen_2_io_14_BufferedReader__n11_SliceReader__realm_dynamic' /tmp/runes_core_std_io_realms.c
	@grep -Fq 'read_line_from__n51___runes_gen_2_io_14_BufferedReader__n11_SliceReader__realm_regional' /tmp/runes_core_std_io_realms.c
	@grep -Fq 'read_line_from__n51___runes_gen_2_io_14_BufferedReader__n11_SliceReader__realm_gc' /tmp/runes_core_std_io_realms.c
	@if grep -E 'runes_storage_try_(allocate|resize)_' /tmp/runes_core_std_io_realms.c | grep -v '^extern ' >/dev/null; then \
		echo 'borrowed std.io buffering unexpectedly allocated'; exit 1; \
	fi
	./$(TARGET) src/tests/samples/core_codegen_std_io_stream_adapters.runes --emit-c /tmp/runes_core_std_io_stream_adapters.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_io_stream_adapters.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_io_stream_adapters
	@test "$$(printf 'connected world\n' | /tmp/runes_core_std_io_stream_adapters)" = "connected world"
	./$(TARGET) src/tests/samples/core_codegen_std_path.runes --emit-c /tmp/runes_core_std_path.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_path.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_path
	@test "$$(/tmp/runes_core_std_path)" = "true"
	./$(TARGET) src/tests/samples/core_codegen_std_path_realms.runes --emit-c /tmp/runes_core_std_path_realms.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_path_realms.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_path_realms
	@test "$$(/tmp/runes_core_std_path_realms)" = "true true true"
	@grep -Fq "runes_storage_try_resize_dynamic" /tmp/runes_core_std_path_realms.c
	@grep -Fq "runes_storage_try_resize_regional" /tmp/runes_core_std_path_realms.c
	@grep -Fq "runes_storage_try_resize_gc" /tmp/runes_core_std_path_realms.c
	@grep -Eq "__runes_realm_method_9_normalize__.*__dynamic" /tmp/runes_core_std_path_realms.c
	@grep -Eq "__runes_realm_method_9_normalize__.*__regional" /tmp/runes_core_std_path_realms.c
	@grep -Eq "__runes_realm_method_9_normalize__.*__gc" /tmp/runes_core_std_path_realms.c
	./$(TARGET) src/tests/samples/core_codegen_std_path_failures.runes --emit-c /tmp/runes_core_std_path_failures.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_path_failures.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_path_failures
	@test "$$(/tmp/runes_core_std_path_failures)" = "true"
	python3 src/tests/path_differential_test.py ./$(TARGET)
	./$(TARGET) src/tests/samples/core_codegen_std_fs.runes --emit-c /tmp/runes_core_std_fs.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror -pedantic /tmp/runes_core_std_fs.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_fs
	@tmp=$$(mktemp -d); actual=$$(cd "$$tmp" && /tmp/runes_core_std_fs); rmdir "$$tmp"; test "$$actual" = "true"
	./$(TARGET) src/tests/samples/core_codegen_std_fs_failures.runes --emit-c /tmp/runes_core_std_fs_failures.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror -pedantic /tmp/runes_core_std_fs_failures.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_fs_failures
	@tmp=$$(mktemp -d); actual=$$(cd "$$tmp" && /tmp/runes_core_std_fs_failures); rmdir "$$tmp"; test "$$actual" = "true true"
	./$(TARGET) src/tests/samples/core_codegen_std_fs_realms.runes --emit-c /tmp/runes_core_std_fs_realms.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror -pedantic /tmp/runes_core_std_fs_realms.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_fs_realms
	@tmp=$$(mktemp -d); actual=$$(cd "$$tmp" && /tmp/runes_core_std_fs_realms); rmdir "$$tmp"; test "$$actual" = "true true true"
	@grep -Eq "__runes_realm_10_realm_case__dynamic" /tmp/runes_core_std_fs_realms.c
	@grep -Eq "__runes_realm_10_realm_case__regional" /tmp/runes_core_std_fs_realms.c
	@grep -Eq "__runes_realm_10_realm_case__gc" /tmp/runes_core_std_fs_realms.c
	./$(TARGET) src/tests/samples/core_codegen_std_fs_fake.runes --emit-c /tmp/runes_core_std_fs_fake.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror -pedantic /tmp/runes_core_std_fs_fake.c src/tests/fixtures/fs_fake_syscall.c src/runtime.c src/utils/arena.c -o /tmp/runes_core_std_fs_fake
	@test "$$(/tmp/runes_core_std_fs_fake)" = "true"
	./$(TARGET) src/tests/samples/core_codegen_std_fs_descriptors.runes --emit-c /tmp/runes_core_std_fs_descriptors.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror -pedantic /tmp/runes_core_std_fs_descriptors.c src/tests/fixtures/fs_fd_count.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_fs_descriptors
	@tmp=$$(mktemp -d); actual=$$(cd "$$tmp" && /tmp/runes_core_std_fs_descriptors); rmdir "$$tmp"; test "$$actual" = "true"
	@if ./$(TARGET) --target x86_64-unknown-linux-none src/tests/fixtures/std_fs_unsupported.runes >/tmp/runes_core_std_fs_unsupported.out 2>&1; then \
		echo 'expected hosted std.fs to be unavailable for a freestanding target'; exit 1; \
	fi
	@grep -Fq 'could not resolve module path' /tmp/runes_core_std_fs_unsupported.out
	@if ./$(TARGET) src/tests/samples/core_string_stack_error.runes >/tmp/runes_core_string_stack_error.out 2>&1; then \
		echo 'expected stack String construction to be rejected'; exit 1; \
	fi
	@grep -Fq 'storage intrinsic is not available in a stack function' /tmp/runes_core_string_stack_error.out
	./$(TARGET) src/tests/samples/core_string_boundary_failure.runes --emit-c /tmp/runes_core_string_boundary_failure.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_string_boundary_failure.c $(RUNTIME_SRCS) -o /tmp/runes_core_string_boundary_failure
	@if /tmp/runes_core_string_boundary_failure >/tmp/runes_core_string_boundary_failure.out 2>&1; then \
		echo 'expected invalid ordinary String boundary to terminate'; exit 1; \
	fi
	@grep -Fq 'string byte range splits a UTF-8 scalar' /tmp/runes_core_string_boundary_failure.out
	./$(TARGET) src/tests/samples/core_string_ordinary_failure.runes --emit-c /tmp/runes_core_string_ordinary_failure.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_string_ordinary_failure.c $(RUNTIME_SRCS) -o /tmp/runes_core_string_ordinary_failure
	@if /tmp/runes_core_string_ordinary_failure >/tmp/runes_core_string_ordinary_failure.out 2>&1; then \
		echo 'expected ordinary String allocation failure to terminate'; exit 1; \
	fi
	@grep -Fq 'storage operation failed: out of memory' /tmp/runes_core_string_ordinary_failure.out
	./$(TARGET) src/tests/samples/core_vec_ordinary_failure.runes --emit-c /tmp/runes_core_vec_ordinary_failure.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_vec_ordinary_failure.c $(RUNTIME_SRCS) -o /tmp/runes_core_vec_ordinary_failure
	@if /tmp/runes_core_vec_ordinary_failure >/tmp/runes_core_vec_ordinary_failure.out 2>&1; then \
		echo 'expected ordinary Vec allocation failure to terminate'; exit 1; \
	fi
	@grep -Fq 'storage operation failed: out of memory' /tmp/runes_core_vec_ordinary_failure.out
	./$(TARGET) src/tests/samples/core_codegen_std_io_output.runes --emit-c /tmp/runes_core_std_io_output.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_io_output.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_io_output
	@if grep -E 'runes_(alloc|alloc_typed|raw_alloc|raw_alloc_aligned|gc_alloc)\(' /tmp/runes_core_std_io_output.c | grep -v '^extern ' >/dev/null; then \
		echo 'std.io basic output unexpectedly allocated'; exit 1; \
	fi
	@/tmp/runes_core_std_io_output >/tmp/runes_core_std_io_output.out 2>/tmp/runes_core_std_io_output.err
	@test "$$(cat /tmp/runes_core_std_io_output.out)" = "$$(printf 'alpha beta\n\ntrue true true true true true')"
	@test "$$(cat /tmp/runes_core_std_io_output.err)" = "warning!"
	./$(TARGET) src/tests/samples/core_codegen_std_io_exact_bytes.runes --emit-c /tmp/runes_core_std_io_exact_bytes.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_io_exact_bytes.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_io_exact_bytes
	@/tmp/runes_core_std_io_exact_bytes >/tmp/runes_core_std_io_exact_bytes.out
	@test "$$(od -An -t u1 /tmp/runes_core_std_io_exact_bytes.out | xargs)" = "65 0 66 104 195 169 231 149 140"
	@if ./$(TARGET) --target x86_64-unknown-linux-none src/tests/samples/core_codegen_std_io_output.runes >/tmp/runes_core_std_io_unsupported.out 2>&1; then \
		echo 'expected hosted std.io to be unavailable for a freestanding target'; exit 1; \
	fi
	@grep -Fq "Module has no member 'write'" /tmp/runes_core_std_io_unsupported.out
	./$(TARGET) src/tests/samples/core_codegen_std_io_read.runes --emit-c /tmp/runes_core_std_io_read.c
	@$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_io_read.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_io_read || { \
		code=$$?; echo "std.io read C compilation failed with status $$code"; exit $$code; \
	}
	@actual="$$(printf xyz | /tmp/runes_core_std_io_read)"; \
		if [ "$$actual" != "3 120 121 122 true" ]; then \
			echo "unexpected std.io read output: $$actual"; exit 1; \
		fi
	./$(TARGET) src/tests/samples/core_codegen_std_io_large_read.runes --emit-c /tmp/runes_core_std_io_large_read.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_io_large_read.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_io_large_read
	@actual="$$(head -c 8192 /dev/zero | tr '\0' A | /tmp/runes_core_std_io_large_read)"; \
		if [ "$$actual" != "true true true true" ]; then \
			echo "unexpected std.io large-read output: $$actual"; exit 1; \
		fi
	./$(TARGET) src/tests/samples/core_codegen_std_io_fake.runes --emit-c /tmp/runes_core_std_io_fake.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_io_fake.c src/tests/fixtures/io_fake_syscall.c src/runtime.c src/utils/arena.c -o /tmp/runes_core_std_io_fake
	@test "$$(/tmp/runes_core_std_io_fake)" = "true true true true true true true true true true true true true true 5 8 4"
	./$(TARGET) src/tests/samples/core_codegen_std_io_invalid_count.runes --emit-c /tmp/runes_core_std_io_invalid_count.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_io_invalid_count.c src/tests/fixtures/io_invalid_count_syscall.c src/runtime.c src/utils/arena.c -o /tmp/runes_core_std_io_invalid_count
	@test "$$(/tmp/runes_core_std_io_invalid_count)" = "true true"
	./$(TARGET) src/tests/samples/core_codegen_std_io_broken_pipe.runes --emit-c /tmp/runes_core_std_io_broken_pipe.c
	@grep -Fq 'runes_runtime_init();' /tmp/runes_core_std_io_broken_pipe.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_io_broken_pipe.c src/tests/fixtures/io_broken_pipe.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_io_broken_pipe
	@/tmp/runes_core_std_io_broken_pipe >/tmp/runes_core_std_io_broken_pipe.out 2>/tmp/runes_core_std_io_broken_pipe.err
	@test ! -s /tmp/runes_core_std_io_broken_pipe.out
	@test "$$(cat /tmp/runes_core_std_io_broken_pipe.err)" = "broken pipe mapped"
	./$(TARGET) src/tests/samples/core_codegen_modules.runes --emit-c /tmp/runes_core_modules.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_modules.c $(RUNTIME_SRCS) -o /tmp/runes_core_modules
	@test "$$(/tmp/runes_core_modules)" = "20 42"
	./$(TARGET) src/tests/samples/core_codegen_import_aliases.runes --emit-c /tmp/runes_core_import_aliases.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_import_aliases.c $(RUNTIME_SRCS) -o /tmp/runes_core_import_aliases
	@test "$$(/tmp/runes_core_import_aliases)" = "21 true 42 7 11 13 2 true 42 -1 17"
	@if [ "$$(uname -s)" = Linux ] && [ "$$(uname -m)" = x86_64 ]; then \
		./$(TARGET) src/tests/samples/core_codegen_linux_syscalls.runes --emit-c /tmp/runes_core_linux_syscalls.c; \
		$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_linux_syscalls.c $(RUNTIME_SRCS) -o /tmp/runes_core_linux_syscalls; \
		test "$$(/tmp/runes_core_linux_syscalls)" = "linux true 9 true true true"; \
	fi
	bash src/tests/linux_uapi_test.bash
	./$(TARGET) src/tests/samples/core_codegen_module_name_collision.runes --emit-c /tmp/runes_core_module_name_collision.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_module_name_collision.c $(RUNTIME_SRCS) -o /tmp/runes_core_module_name_collision
	@test "$$(/tmp/runes_core_module_name_collision)" = "20 22"
	./$(TARGET) src/tests/module_fixtures/flat/main.runes --emit-c /tmp/runes_core_modules_flat.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_modules_flat.c $(RUNTIME_SRCS) -o /tmp/runes_core_modules_flat
	@test "$$(/tmp/runes_core_modules_flat)" = "42 42"
	./$(TARGET) src/tests/module_fixtures/directory/main.runes --emit-c /tmp/runes_core_modules_directory.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_modules_directory.c $(RUNTIME_SRCS) -o /tmp/runes_core_modules_directory
	@test "$$(/tmp/runes_core_modules_directory)" = "42"
	./$(TARGET) --stdlib src/tests/module_fixtures/direct_std src/tests/module_fixtures/direct_std/core.runes
	@if ./$(TARGET) --stdlib src/tests/module_fixtures/direct_std_invalid src/tests/module_fixtures/direct_std_invalid/broken.runes >/tmp/runes_direct_std_invalid.out 2>&1; then \
		echo 'expected invalid directly compiled stdlib module to fail'; exit 1; \
	fi
	@grep -Fq "undefined identifier 'missing'" /tmp/runes_direct_std_invalid.out
	./$(TARGET) --stdlib src/tests/module_fixtures/lazy_std src/tests/module_fixtures/lazy_std_main.runes --emit-c /tmp/runes_lazy_std.c
	@! grep -q 'broken' /tmp/runes_lazy_std.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_lazy_std.c $(RUNTIME_SRCS) -o /tmp/runes_lazy_std
	@test "$$(/tmp/runes_lazy_std)" = "42"
	@if ./$(TARGET) src/tests/module_fixtures/ambiguous/main.runes >/tmp/runes_module_ambiguous.out 2>&1; then \
		echo 'expected ambiguous filesystem module to fail'; exit 1; \
	fi
	@grep -Fq "Module 'item' is ambiguous" /tmp/runes_module_ambiguous.out
	./$(TARGET) src/tests/samples/core_arrays_pointers.runes --emit-c /tmp/runes_core_arrays_pointers.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_arrays_pointers.c $(RUNTIME_SRCS) -o /tmp/runes_core_arrays_pointers
	/tmp/runes_core_arrays_pointers
	./$(TARGET) src/tests/samples/core_codegen_systems.runes --emit-c /tmp/runes_core_systems.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_systems.c $(RUNTIME_SRCS) -o /tmp/runes_core_systems
	@test "$$(/tmp/runes_core_systems)" = "16 8 9 42"
	./$(TARGET) src/tests/samples/core_codegen_systems_attributes.runes --emit-c /tmp/runes_core_systems_attributes.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_systems_attributes.c $(RUNTIME_SRCS) -o /tmp/runes_core_systems_attributes
	@test "$$(/tmp/runes_core_systems_attributes)" = "42 16 16 2 42 42"
	@nm /tmp/runes_core_systems_attributes | grep -Fq 'runes_exported_answer'
	@nm /tmp/runes_core_systems_attributes | grep -Fq 'runes_exported_counter'
	@if ./$(TARGET) src/tests/codegen_failures/interrupt.runes --emit-c /tmp/runes_interrupt.c >/tmp/runes_interrupt.out 2>&1; then \
		echo 'expected unsupported interrupt lowering to fail'; exit 1; \
	fi
	@grep -Fq '#[interrupt] is not supported by the v0.1 C backend' /tmp/runes_interrupt.out
	./$(TARGET) src/tests/samples/core_codegen_promote.runes --emit-c /tmp/runes_core_promote.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_promote.c $(RUNTIME_SRCS) -o /tmp/runes_core_promote
	@test "$$(/tmp/runes_core_promote)" = "42"
	./$(TARGET) src/tests/samples/core_codegen_deep_promotion.runes --emit-c /tmp/runes_core_deep_promotion.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_deep_promotion.c $(RUNTIME_SRCS) -o /tmp/runes_core_deep_promotion
	@test "$$(/tmp/runes_core_deep_promotion)" = "true true 99 3"
	./$(TARGET) src/tests/samples/core_codegen_promote_aggregates.runes --emit-c /tmp/runes_core_promote_aggregates.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_promote_aggregates.c $(RUNTIME_SRCS) -o /tmp/runes_core_promote_aggregates
	@test "$$(/tmp/runes_core_promote_aggregates)" = "$$(printf 'true true 42\ntrue')"
	./$(TARGET) src/tests/samples/core_codegen_promote_slices.runes --emit-c /tmp/runes_core_promote_slices.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_promote_slices.c $(RUNTIME_SRCS) -o /tmp/runes_core_promote_slices
	@test "$$(/tmp/runes_core_promote_slices)" = "40 77 3 true 91"
	./$(TARGET) src/tests/samples/core_codegen_regional_arena.runes --emit-c /tmp/runes_core_regional_arena.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_regional_arena.c $(RUNTIME_SRCS) -o /tmp/runes_core_regional_arena
	@test "$$(/tmp/runes_core_regional_arena)" = "42 43"
	./$(TARGET) src/tests/samples/core_codegen_regional_fallible_cleanup.runes --emit-c /tmp/runes_core_regional_fallible_cleanup.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_regional_fallible_cleanup.c $(RUNTIME_SRCS) -o /tmp/runes_core_regional_fallible_cleanup
	@test "$$(/tmp/runes_core_regional_fallible_cleanup)" = "42 -1 0 0"
	./$(TARGET) src/tests/samples/core_codegen_flex_specialization.runes --emit-c /tmp/runes_core_flex_specialization.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_flex_specialization.c $(RUNTIME_SRCS) -o /tmp/runes_core_flex_specialization
	@test "$$(/tmp/runes_core_flex_specialization)" = "15 16 17 18"
	@for realm in stack dynamic regional gc; do \
		grep -Fq "__runes_realm_7_add_one__$$realm" /tmp/runes_core_flex_specialization.c || exit 1; \
		grep -Fq "__runes_realm_9_countdown__$$realm" /tmp/runes_core_flex_specialization.c || exit 1; \
		grep -Fq "__runes_realm_13_realm_helpers_5_boost__$$realm" /tmp/runes_core_flex_specialization.c || exit 1; \
		grep -Fq "__realm_$$realm" /tmp/runes_core_flex_specialization.c || exit 1; \
	done
	./$(TARGET) src/tests/samples/core_codegen_flex_allocation_lowering.runes --emit-c /tmp/runes_core_flex_allocation_lowering.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_flex_allocation_lowering.c $(RUNTIME_SRCS) -o /tmp/runes_core_flex_allocation_lowering
	@test "$$(/tmp/runes_core_flex_allocation_lowering)" = "10 20 30"
	@grep -Fq "runes_raw_alloc_aligned(sizeof" /tmp/runes_core_flex_allocation_lowering.c
	@grep -Fq "runes_regional_alloc(sizeof" /tmp/runes_core_flex_allocation_lowering.c
	@grep -Fq "runes_gc_alloc(sizeof" /tmp/runes_core_flex_allocation_lowering.c
	@! grep -Eq '= .*runes_alloc(_typed)?[(]' /tmp/runes_core_flex_allocation_lowering.c
	./$(TARGET) src/tests/samples/core_codegen_when_realm.runes --emit-c /tmp/runes_core_when_realm.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_when_realm.c $(RUNTIME_SRCS) -o /tmp/runes_core_when_realm
	@test "$$(/tmp/runes_core_when_realm)" = "1 2 3 4 5"
	@! grep -Fq 'unavailable_gc_backend' /tmp/runes_core_when_realm.c
	@for realm in stack dynamic regional gc; do \
		grep -Fq "__runes_realm_12_realm_number__$$realm" /tmp/runes_core_when_realm.c || exit 1; \
		grep -Fq "__runes_realm_16_delegated_number__$$realm" /tmp/runes_core_when_realm.c || exit 1; \
		grep -Fq "__runes_gen_4_keep__n3_i32__realm_$$realm" /tmp/runes_core_when_realm.c || exit 1; \
	done
	./$(TARGET) src/tests/samples/core_codegen_realm_overload_functions.runes --emit-c /tmp/runes_core_realm_overload_functions.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_realm_overload_functions.c $(RUNTIME_SRCS) -o /tmp/runes_core_realm_overload_functions
	@test "$$(/tmp/runes_core_realm_overload_functions)" = "10 20 30 40 50 60 0 70"
	@for realm in stack dynamic regional gc; do \
		grep -Fq "__runes_overload_11_realm_value__$$realm" /tmp/runes_core_realm_overload_functions.c || exit 1; \
	done
	@grep -Fq "__runes_overload_8_identity__dynamic__n3_i32" /tmp/runes_core_realm_overload_functions.c
	@grep -Fq "__runes_overload_8_identity__gc__n3_i32" /tmp/runes_core_realm_overload_functions.c
	@! grep -Fq "__runes_overload_8_identity__stack" /tmp/runes_core_realm_overload_functions.c
	@! grep -Fq "__runes_overload_8_identity__regional" /tmp/runes_core_realm_overload_functions.c
	./$(TARGET) src/tests/samples/core_codegen_realm_overload_methods.runes --emit-c /tmp/runes_core_realm_overload_methods.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_realm_overload_methods.c $(RUNTIME_SRCS) -o /tmp/runes_core_realm_overload_methods
	@test "$$(/tmp/runes_core_realm_overload_methods)" = "37 48 59 70 70"
	@for realm in dynamic regional gc; do \
		grep -Fq "__runes_realm_method_4_read__n3_Box__$$realm" /tmp/runes_core_realm_overload_methods.c || exit 1; \
		grep -Fq "__runes_realm_method_4_mode__n7_ModeBox__$$realm" /tmp/runes_core_realm_overload_methods.c || exit 1; \
		grep -Fq "__runes_realm_method_4_keep__n3_Box__$$realm__n3_i32" /tmp/runes_core_realm_overload_methods.c || exit 1; \
	done
	@grep -Fq "__runes_realm_method_3_get__n10_GenericBoxgn3_i32e__dynamic" /tmp/runes_core_realm_overload_methods.c
	@grep -Fq "__runes_realm_method_3_get__n10_GenericBoxgn3_i32e__gc" /tmp/runes_core_realm_overload_methods.c
	./$(TARGET) src/tests/samples/core_codegen_realm_overload_imports.runes --emit-c /tmp/runes_core_realm_overload_imports.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_realm_overload_imports.c $(RUNTIME_SRCS) -o /tmp/runes_core_realm_overload_imports
	@test "$$(/tmp/runes_core_realm_overload_imports)" = "1 2"
	./$(TARGET) src/tests/samples/core_codegen_realm_overload_allocation.runes --emit-c /tmp/runes_core_realm_overload_allocation.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_realm_overload_allocation.c $(RUNTIME_SRCS) -o /tmp/runes_core_realm_overload_allocation
	@test "$$(/tmp/runes_core_realm_overload_allocation)" = "11 22 33"
	@grep -Fq "runes_raw_alloc_aligned(sizeof" /tmp/runes_core_realm_overload_allocation.c
	@grep -Fq "runes_regional_alloc(sizeof" /tmp/runes_core_realm_overload_allocation.c
	@grep -Fq "runes_gc_alloc(sizeof" /tmp/runes_core_realm_overload_allocation.c
	@! grep -Eq '= .*runes_alloc(_typed)?[(]' /tmp/runes_core_realm_overload_allocation.c
	./$(TARGET) src/tests/samples/core_codegen_realm_type_layouts.runes --emit-c /tmp/runes_core_realm_type_layouts.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_realm_type_layouts.c $(RUNTIME_SRCS) -o /tmp/runes_core_realm_type_layouts
	@test "$$(/tmp/runes_core_realm_type_layouts)" = "18 36 100 300 40"
	@grep -Fq "__runes_realm_type_4_Cell__dynamic" /tmp/runes_core_realm_type_layouts.c
	@grep -Fq "__runes_realm_type_4_Cell__gc" /tmp/runes_core_realm_type_layouts.c
	@grep -Fq "__runes_owner_signature_13_identity_cell__4_Cell_n34___runes_realm_type_4_Cell__dynamic" /tmp/runes_core_realm_type_layouts.c
	@grep -Fq "__runes_owner_signature_13_identity_cell__4_Cell_n29___runes_realm_type_4_Cell__gc" /tmp/runes_core_realm_type_layouts.c
	@! grep -Fq "__runes_realm_type_4_Cell__regional" /tmp/runes_core_realm_type_layouts.c
	./$(TARGET) src/tests/samples/core_codegen_realm_storage.runes --emit-c /tmp/runes_core_realm_storage.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_realm_storage.c $(RUNTIME_SRCS) -o /tmp/runes_core_realm_storage
	@test "$$(/tmp/runes_core_realm_storage)" = "60 15 42 true 7 8 123 true"
	@grep -Fq "runes_storage_try_allocate_dynamic" /tmp/runes_core_realm_storage.c
	@grep -Fq "runes_storage_try_allocate_regional" /tmp/runes_core_realm_storage.c
	@grep -Fq "runes_storage_try_allocate_gc" /tmp/runes_core_realm_storage.c
	@grep -Fq "runes_storage_try_resize_dynamic" /tmp/runes_core_realm_storage.c
	@grep -Fq "runes_storage_try_resize_regional" /tmp/runes_core_realm_storage.c
	@grep -Fq "runes_storage_try_resize_gc" /tmp/runes_core_realm_storage.c
	@grep -Fq "runes_storage_set_initialized_dynamic" /tmp/runes_core_realm_storage.c
	@grep -Fq "runes_storage_set_initialized_regional" /tmp/runes_core_realm_storage.c
	@grep -Fq "runes_storage_set_initialized_gc" /tmp/runes_core_realm_storage.c
	./$(TARGET) src/tests/samples/core_codegen_allocate_dynamic.runes --emit-c /tmp/runes_core_allocate_dynamic.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_allocate_dynamic.c $(RUNTIME_SRCS) -o /tmp/runes_core_allocate_dynamic
	@test "$$(/tmp/runes_core_allocate_dynamic)" = "77 88 true"
	./$(TARGET) src/tests/samples/core_codegen_realm_type_imports.runes --emit-c /tmp/runes_core_realm_type_imports.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_realm_type_imports.c $(RUNTIME_SRCS) -o /tmp/runes_core_realm_type_imports
	@test "$$(/tmp/runes_core_realm_type_imports)" = "5 7"
	./$(TARGET) src/tests/samples/core_codegen_provenance_long_chain.runes --emit-c /tmp/runes_core_provenance_long_chain.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_provenance_long_chain.c $(RUNTIME_SRCS) -o /tmp/runes_core_provenance_long_chain
	@test "$$(/tmp/runes_core_provenance_long_chain)" = "42"
	./$(TARGET) src/tests/samples/core_codegen_if_values.runes --emit-c /tmp/runes_core_if_values.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_if_values.c $(RUNTIME_SRCS) -o /tmp/runes_core_if_values
	@test "$$(/tmp/runes_core_if_values)" = "global negative 42"
	./$(TARGET) src/tests/samples/core_codegen_strings.runes --emit-c /tmp/runes_core_strings.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_strings.c $(RUNTIME_SRCS) -o /tmp/runes_core_strings
	@test "$$(/tmp/runes_core_strings)" = "runes equal true true"
	./$(TARGET) src/tests/samples/core_codegen_c_string_cast.runes --emit-c /tmp/runes_core_c_string_cast.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_c_string_cast.c $(RUNTIME_SRCS) -o /tmp/runes_core_c_string_cast
	@test "$$(/tmp/runes_core_c_string_cast)" = "hé 3"
	./$(TARGET) src/tests/samples/core_codegen_unicode_strings.runes --emit-c /tmp/runes_core_unicode_strings.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_unicode_strings.c $(RUNTIME_SRCS) -o /tmp/runes_core_unicode_strings
	@test "$$(/tmp/runes_core_unicode_strings)" = "13 true true 108 hé 界"
	./$(TARGET) src/tests/samples/core_string_ordering.runes --emit-c /tmp/runes_core_string_ordering.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_string_ordering.c $(RUNTIME_SRCS) -o /tmp/runes_core_string_ordering
	@test "$$(/tmp/runes_core_string_ordering)" = "true true true true"
	./$(TARGET) src/tests/samples/core_codegen_string_bounds_trap.runes --emit-c /tmp/runes_core_string_bounds.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_string_bounds.c $(RUNTIME_SRCS) -o /tmp/runes_core_string_bounds
	@if /tmp/runes_core_string_bounds >/tmp/runes_core_string_bounds.out 2>&1; then \
		echo 'expected string bounds check to trap'; exit 1; \
	fi
	@grep -Fq 'Runes runtime error at 4:16: string byte index out of bounds' /tmp/runes_core_string_bounds.out
	./$(TARGET) src/tests/samples/core_codegen_string_boundary_trap.runes --emit-c /tmp/runes_core_string_boundary.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_string_boundary.c $(RUNTIME_SRCS) -o /tmp/runes_core_string_boundary
	@if /tmp/runes_core_string_boundary >/tmp/runes_core_string_boundary.out 2>&1; then \
		echo 'expected UTF-8 boundary check to trap'; exit 1; \
	fi
	@grep -Fq 'string byte range splits a UTF-8 scalar' /tmp/runes_core_string_boundary.out
	./$(TARGET) src/tests/samples/core_codegen_char_cast.runes --emit-c /tmp/runes_core_char_cast.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_char_cast.c $(RUNTIME_SRCS) -o /tmp/runes_core_char_cast
	@test "$$(/tmp/runes_core_char_cast)" = "🌍 127757"
	./$(TARGET) src/tests/samples/core_codegen_char_cast_trap.runes --emit-c /tmp/runes_core_char_cast_trap.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_char_cast_trap.c $(RUNTIME_SRCS) -o /tmp/runes_core_char_cast_trap
	@if /tmp/runes_core_char_cast_trap >/tmp/runes_core_char_cast_trap.out 2>&1; then \
		echo 'expected invalid Unicode scalar cast to trap'; exit 1; \
	fi
	@grep -Fq 'integer is not a Unicode scalar' /tmp/runes_core_char_cast_trap.out
	./$(TARGET) src/tests/samples/core_codegen_named_early_return.runes --emit-c /tmp/runes_core_early_return.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_early_return.c $(RUNTIME_SRCS) -o /tmp/runes_core_early_return
	@test "$$(/tmp/runes_core_early_return)" = "2 -1"
	./$(TARGET) src/tests/samples/core_codegen_nested_functions.runes --emit-c /tmp/runes_core_nested.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_nested.c $(RUNTIME_SRCS) -o /tmp/runes_core_nested
	@test "$$(/tmp/runes_core_nested)" = "42"
	./$(TARGET) src/tests/samples/core_codegen_main_realm_nesting.runes --emit-c /tmp/runes_core_main_realm_nesting.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_main_realm_nesting.c $(RUNTIME_SRCS) -o /tmp/runes_core_main_realm_nesting
	@test "$$(/tmp/runes_core_main_realm_nesting)" = "31"
	@if ./$(TARGET) src/tests/samples/core_stack_nested_dynamic_error.runes >/tmp/runes_core_stack_nested_dynamic_error.out 2>&1; then \
		echo 'expected stack-to-dynamic nesting to be rejected'; exit 1; \
	fi
	@grep -Fq 'Cannot nest dynamic function inside stack realm' /tmp/runes_core_stack_nested_dynamic_error.out
	./$(TARGET) src/tests/samples/core_codegen_nested_captures.runes --emit-c /tmp/runes_core_nested_captures.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_nested_captures.c $(RUNTIME_SRCS) -o /tmp/runes_core_nested_captures
	@test "$$(/tmp/runes_core_nested_captures)" = "15 42 18"
	./$(TARGET) src/tests/samples/core_codegen_function_values.runes --emit-c /tmp/runes_core_function_values.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_function_values.c $(RUNTIME_SRCS) -o /tmp/runes_core_function_values
	@test "$$(/tmp/runes_core_function_values)" = "42 20 42 14 16 18 6 1 18 22 1"
	./$(TARGET) src/tests/samples/core_codegen_move_closure.runes --emit-c /tmp/runes_core_move_closure.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_move_closure.c $(RUNTIME_SRCS) -o /tmp/runes_core_move_closure
	@test "$$(/tmp/runes_core_move_closure)" = "42 45 40 40"
	./$(TARGET) src/tests/samples/core_codegen_promote_closure.runes --emit-c /tmp/runes_core_promote_closure.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_promote_closure.c $(RUNTIME_SRCS) -o /tmp/runes_core_promote_closure
	@test "$$(/tmp/runes_core_promote_closure)" = "42 45"
	./$(TARGET) src/tests/samples/core_codegen_gc_move_closure.runes --emit-c /tmp/runes_core_gc_move_closure.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_gc_move_closure.c $(RUNTIME_SRCS) -o /tmp/runes_core_gc_move_closure
	@test "$$(/tmp/runes_core_gc_move_closure)" = "42"
	./$(TARGET) src/tests/samples/core_codegen_gc_graph.runes --emit-c /tmp/runes_core_gc_graph.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_gc_graph.c $(RUNTIME_SRCS) -o /tmp/runes_core_gc_graph
	@test "$$(/tmp/runes_core_gc_graph)" = "1 2 3 3"
	./$(TARGET) src/tests/samples/core_codegen_gc_typed_sequence.runes --emit-c /tmp/runes_core_gc_typed_sequence.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_gc_typed_sequence.c $(RUNTIME_SRCS) -o /tmp/runes_core_gc_typed_sequence
	@test "$$(/tmp/runes_core_gc_typed_sequence)" = "42 2"
	./$(TARGET) src/tests/samples/core_codegen_promote_gc.runes --emit-c /tmp/runes_core_promote_gc.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_promote_gc.c $(RUNTIME_SRCS) -o /tmp/runes_core_promote_gc
	@test "$$(/tmp/runes_core_promote_gc)" = "true true 42 2"
	./$(TARGET) src/tests/samples/core_codegen_promote_gc_slice.runes --emit-c /tmp/runes_core_promote_gc_slice.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_promote_gc_slice.c $(RUNTIME_SRCS) -o /tmp/runes_core_promote_gc_slice
	@test "$$(/tmp/runes_core_promote_gc_slice)" = "true 42 3"
	./$(TARGET) src/tests/samples/core_codegen_gc_flex_global.runes --emit-c /tmp/runes_core_gc_flex_global.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_gc_flex_global.c $(RUNTIME_SRCS) -o /tmp/runes_core_gc_flex_global
	@test "$$(/tmp/runes_core_gc_flex_global)" = "77 1"
	./$(TARGET) src/tests/samples/core_codegen_gc_temporaries.runes --emit-c /tmp/runes_core_gc_temporaries.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_gc_temporaries.c $(RUNTIME_SRCS) -o /tmp/runes_core_gc_temporaries
	@test "$$(/tmp/runes_core_gc_temporaries)" = "42 3"
	./$(TARGET) src/tests/samples/core_codegen_gc_control_bindings.runes --emit-c /tmp/runes_core_gc_control_bindings.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_gc_control_bindings.c $(RUNTIME_SRCS) -o /tmp/runes_core_gc_control_bindings
	@test "$$(/tmp/runes_core_gc_control_bindings)" = "42 43"
	./$(TARGET) src/tests/samples/core_codegen_interfaces.runes --emit-c /tmp/runes_core_interfaces.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_interfaces.c $(RUNTIME_SRCS) -o /tmp/runes_core_interfaces
	@test "$$(/tmp/runes_core_interfaces)" = "7 9"
	@if ./$(TARGET) src/tests/samples/core_interface_pointer_declaration_error.runes >/tmp/runes_core_interface_pointer_declaration.out 2>&1; then \
		echo 'expected invalid pointer interface receiver declaration to fail'; exit 1; \
	fi
	@grep -Fq 'must use self or self: *Writer as its first parameter' /tmp/runes_core_interface_pointer_declaration.out
	@if ./$(TARGET) src/tests/samples/core_interface_pointer_impl_error.runes >/tmp/runes_core_interface_pointer_impl.out 2>&1; then \
		echo 'expected value receiver implementation of pointer interface to fail'; exit 1; \
	fi
	@grep -Fq "Interface method 'write' has an incompatible receiver" /tmp/runes_core_interface_pointer_impl.out
	./$(TARGET) src/tests/samples/core_codegen_method_name_collision.runes --emit-c /tmp/runes_core_method_collision.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_method_collision.c $(RUNTIME_SRCS) -o /tmp/runes_core_method_collision
	@test "$$(/tmp/runes_core_method_collision)" = "41 42"
	./$(TARGET) src/tests/samples/core_codegen_nullable_pointers.runes --emit-c /tmp/runes_core_nullable.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_nullable.c $(RUNTIME_SRCS) -o /tmp/runes_core_nullable
	@test "$$(/tmp/runes_core_nullable)" = "true true"
	./$(TARGET) src/tests/samples/core_codegen_nullable_unwrap.runes --emit-c /tmp/runes_core_nullable_unwrap.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_nullable_unwrap.c $(RUNTIME_SRCS) -o /tmp/runes_core_nullable_unwrap
	@test "$$(/tmp/runes_core_nullable_unwrap)" = "42"
	./$(TARGET) src/tests/samples/core_codegen_nested_pointer_types.runes --emit-c /tmp/runes_core_nested_pointer_types.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_nested_pointer_types.c $(RUNTIME_SRCS) -o /tmp/runes_core_nested_pointer_types
	@test "$$(/tmp/runes_core_nested_pointer_types)" = "42 42 true"
	./$(TARGET) src/tests/samples/core_codegen_null_unwrap_trap.runes --emit-c /tmp/runes_core_null_unwrap.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_null_unwrap.c $(RUNTIME_SRCS) -o /tmp/runes_core_null_unwrap
	@if /tmp/runes_core_null_unwrap >/tmp/runes_core_null_unwrap.out 2>&1; then \
		echo 'expected null unwrap check to trap'; exit 1; \
	fi
	@grep -Fq 'Runes null error at 3:17: attempted to unwrap a null pointer' /tmp/runes_core_null_unwrap.out
	./$(TARGET) src/tests/samples/core_codegen_bounds_trap.runes --emit-c /tmp/runes_core_bounds.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_bounds.c $(RUNTIME_SRCS) -o /tmp/runes_core_bounds
	@if /tmp/runes_core_bounds >/tmp/runes_core_bounds.out 2>&1; then \
		echo 'expected dynamic bounds check to trap'; exit 1; \
	fi
	@grep -Fq 'Runes bounds error at 4:17: index 2, length 2' /tmp/runes_core_bounds.out
	./$(TARGET) src/tests/samples/core_codegen_overflow_trap.runes --emit-c /tmp/runes_core_overflow.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_overflow.c $(RUNTIME_SRCS) -o /tmp/runes_core_overflow
	@if /tmp/runes_core_overflow >/tmp/runes_core_overflow.out 2>&1; then \
		echo 'expected integer overflow check to trap'; exit 1; \
	fi
	@grep -Fq 'Runes arithmetic error at 4:19: overflow in addition' /tmp/runes_core_overflow.out
	./$(TARGET) src/tests/samples/core_codegen_checked_shifts.runes --emit-c /tmp/runes_core_checked_shifts.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_checked_shifts.c $(RUNTIME_SRCS) -o /tmp/runes_core_checked_shifts
	@test "$$(/tmp/runes_core_checked_shifts)" = "-2 12"
	./$(TARGET) src/tests/samples/core_codegen_narrow_integer_ops.runes --emit-c /tmp/runes_core_narrow_integer_ops.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_narrow_integer_ops.c $(RUNTIME_SRCS) -o /tmp/runes_core_narrow_integer_ops
	@test "$$(/tmp/runes_core_narrow_integer_ops)" = "255 255 255 0"
	./$(TARGET) src/tests/samples/core_codegen_multiline_delimiters.runes --emit-c /tmp/runes_core_multiline_delimiters.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_multiline_delimiters.c $(RUNTIME_SRCS) -o /tmp/runes_core_multiline_delimiters
	@test "$$(/tmp/runes_core_multiline_delimiters)" = "424242"
	./$(TARGET) src/tests/samples/core_codegen_slices.runes --emit-c /tmp/runes_core_slices.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_slices.c $(RUNTIME_SRCS) -o /tmp/runes_core_slices
	@test "$$(/tmp/runes_core_slices)" = "4 2 21 101 101"
	./$(TARGET) src/tests/samples/core_codegen_slice_aggregates.runes --emit-c /tmp/runes_core_slice_aggregates.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_slice_aggregates.c $(RUNTIME_SRCS) -o /tmp/runes_core_slice_aggregates
	@test "$$(/tmp/runes_core_slice_aggregates)" = "$$(printf '20 3\n28')"
	./$(TARGET) src/tests/samples/core_codegen_slice_methods.runes --emit-c /tmp/runes_core_slice_methods.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_slice_methods.c $(RUNTIME_SRCS) -o /tmp/runes_core_slice_methods
	@test "$$(/tmp/runes_core_slice_methods)" = "62 62"
	./$(TARGET) src/tests/samples/core_codegen_std_bytes.runes --emit-c /tmp/runes_core_std_bytes.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -Werror /tmp/runes_core_std_bytes.c $(RUNTIME_SRCS) -o /tmp/runes_core_std_bytes
	@test "$$(/tmp/runes_core_std_bytes | tail -n 1)" = "1 4 0 7 true false false true true false 0 2 3 99 true false false true 99 true true"
	./$(TARGET) src/tests/samples/core_codegen_raw_slice.runes --emit-c /tmp/runes_core_raw_slice.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_raw_slice.c $(RUNTIME_SRCS) -o /tmp/runes_core_raw_slice
	@test "$$(/tmp/runes_core_raw_slice)" = "42 3"
	./$(TARGET) src/tests/samples/core_codegen_zero_length_slice.runes --emit-c /tmp/runes_core_zero_slice.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_zero_slice.c $(RUNTIME_SRCS) -o /tmp/runes_core_zero_slice
	@test "$$(/tmp/runes_core_zero_slice)" = "0"
	./$(TARGET) src/tests/samples/core_codegen_slice_bounds_trap.runes --emit-c /tmp/runes_core_slice_bounds.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_slice_bounds.c $(RUNTIME_SRCS) -o /tmp/runes_core_slice_bounds
	@if /tmp/runes_core_slice_bounds >/tmp/runes_core_slice_bounds.out 2>&1; then \
		echo 'expected slice bounds check to trap'; exit 1; \
	fi
	@grep -Fq 'Runes bounds error at 4:16: index 2, length 2' /tmp/runes_core_slice_bounds.out
	./$(TARGET) src/tests/samples/core_codegen_slice_range_trap.runes --emit-c /tmp/runes_core_slice_range.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_slice_range.c $(RUNTIME_SRCS) -o /tmp/runes_core_slice_range
	@if /tmp/runes_core_slice_range >/tmp/runes_core_slice_range.out 2>&1; then \
		echo 'expected invalid slice range to trap'; exit 1; \
	fi
	@grep -Fq 'invalid slice range 2..1 for length 3' /tmp/runes_core_slice_range.out
	./$(TARGET) src/tests/samples/core_codegen_negation_trap.runes --emit-c /tmp/runes_core_negation.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_negation.c $(RUNTIME_SRCS) -o /tmp/runes_core_negation
	@if /tmp/runes_core_negation >/tmp/runes_core_negation.out 2>&1; then \
		echo 'expected integer negation check to trap'; exit 1; \
	fi
	@grep -Fq 'Runes arithmetic error at 3:11: overflow in negation' /tmp/runes_core_negation.out
	./$(TARGET) src/tests/samples/core_codegen_shift_overflow_trap.runes --emit-c /tmp/runes_core_shift_overflow.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_shift_overflow.c $(RUNTIME_SRCS) -o /tmp/runes_core_shift_overflow
	@if /tmp/runes_core_shift_overflow >/tmp/runes_core_shift_overflow.out 2>&1; then \
		echo 'expected left-shift overflow check to trap'; exit 1; \
	fi
	@grep -Fq 'Runes arithmetic error at 3:17: overflow in left shift' /tmp/runes_core_shift_overflow.out
	./$(TARGET) src/tests/samples/core_codegen_shift_count_trap.runes --emit-c /tmp/runes_core_shift_count.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_shift_count.c $(RUNTIME_SRCS) -o /tmp/runes_core_shift_count
	@if /tmp/runes_core_shift_count >/tmp/runes_core_shift_count.out 2>&1; then \
		echo 'expected invalid shift count check to trap'; exit 1; \
	fi
	@grep -Fq 'Runes arithmetic error at 4:17: invalid shift count' /tmp/runes_core_shift_count.out
	./$(TARGET) src/tests/samples/core_codegen_array_return.runes --emit-c /tmp/runes_core_array_return.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_core_array_return.c $(RUNTIME_SRCS) -o /tmp/runes_core_array_return
	@test "$$(/tmp/runes_core_array_return)" = "42"
	./$(TARGET) src/tests/samples/test_error_flow.runes --emit-c /tmp/runes_error_flow.c
	$(CC) -Isrc -std=c11 -Wall -Wextra /tmp/runes_error_flow.c $(RUNTIME_SRCS) -o /tmp/runes_error_flow
	@/tmp/runes_error_flow > /tmp/runes_error_flow.out
	@sed -n '1p' /tmp/runes_error_flow.out | grep -Eq '^caught: [0-9]+$$'
	@sed -n '2p' /tmp/runes_error_flow.out | grep -Fxq '0'
	@sed -n '3p' /tmp/runes_error_flow.out | grep -Fxq '2 0'
	@test "$$(wc -l < /tmp/runes_error_flow.out)" -eq 3
	@for f in src/tests/samples/core_*_error.runes; do \
		pattern=$$(sed -n 's/^-- EXPECT FAIL: //p' "$$f"); \
		if ./$(TARGET) "$$f" >/tmp/runes_expected_error 2>&1; then \
			echo "expected failure compiled successfully: $$f"; exit 1; \
		fi; \
		if ! grep -Fq "$$pattern" /tmp/runes_expected_error; then \
			echo "missing expected diagnostic in $$f: $$pattern"; exit 1; \
		fi; \
	done

test-tooling: $(TARGET)
	@test "$$(./$(TARGET) --target-info)" = "x86_64-unknown-linux-gnu"
	@test "$$(./$(TARGET) --target x86_64-unknown-runes-none --target-info)" = "x86_64-unknown-runes-none"
	@if ./$(TARGET) --target invalid-target --target-info >/tmp/runes_invalid_target.out 2>&1; then \
		echo 'expected unsupported target to fail'; exit 1; \
	fi
	@grep -Fq 'Unsupported target triple: invalid-target' /tmp/runes_invalid_target.out
	./runec check src/examples/hello_codegen.runes
	./runec build src/examples/hello_codegen.runes -o /tmp/runes_tooling_test
	@test "$$(/tmp/runes_tooling_test)" = "hello world"
	./runec check src/examples/language_tour.runes
	./runec build src/examples/language_tour.runes -o /tmp/runes_language_tour
	@test "$$(/tmp/runes_language_tour)" = "42 42 42 0"
	cd src/tests/project_fixtures/workspace && ../../../../runec check
	cd src/tests/project_fixtures/workspace && ../../../../runec build -o /tmp/runes_workspace_project
	@test "$$(/tmp/runes_workspace_project)" = "42"
	@cd src/tests/project_fixtures/workspace && ../../../../runec project | grep -Fq 'target: x86_64-unknown-linux-gnu'
	@cd src/tests/project_fixtures/workspace && ../../../../runec project --target x86_64-unknown-runes-none | grep -Fq 'target: x86_64-unknown-runes-none'
	@if cd src/tests/project_fixtures/cycle && ../../../../runec check >/tmp/runes_project_cycle.out 2>&1; then \
		echo 'expected cyclic project modules to fail'; exit 1; \
	fi
	@grep -Fq 'Cyclic module dependency:' /tmp/runes_project_cycle.out
	@if cd src/tests/project_fixtures/ambiguous_roots && ../../../../runec check >/tmp/runes_project_ambiguous.out 2>&1; then \
		echo 'expected ambiguous project modules to fail'; exit 1; \
	fi
	@grep -Fq "Module 'helper' is ambiguous across module roots" /tmp/runes_project_ambiguous.out
	@if cd src/tests/project_fixtures/invalid_manifest && ../../../../runec check >/tmp/runes_project_manifest.out 2>&1; then \
		echo 'expected unknown manifest field to fail'; exit 1; \
	fi
	@grep -Fq 'manifest error: unknown field' /tmp/runes_project_manifest.out

test-zed:
	bash editors/zed/test.bash

test: test-unit test-core test-tooling test-docs test-codegen-scale test-differential test-lsp

test-docs: $(TARGET)
	bash docs/test.bash

test-codegen-scale: $(TARGET)
	bash src/tests/codegen_scale_test.bash

test-differential: $(TARGET)
	bash src/tests/codegen_differential_test.bash

test-samples: $(TARGET)
	bash src/tests/tester.bash

test-codegen: $(TARGET)
	bash src/tests/codegen_inventory.bash

test-runtime-sanitize: $(TARGET)
	./$(TARGET) src/tests/samples/core_codegen_deep_promotion.runes --emit-c /tmp/runes_asan_deep_promotion.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_deep_promotion.c $(RUNTIME_SRCS) -o /tmp/runes_asan_deep_promotion
	ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_deep_promotion >/dev/null
	./$(TARGET) src/tests/samples/core_codegen_promote_aggregates.runes --emit-c /tmp/runes_asan_promote_aggregates.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_promote_aggregates.c $(RUNTIME_SRCS) -o /tmp/runes_asan_promote_aggregates
	ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_promote_aggregates >/dev/null
	./$(TARGET) src/tests/samples/core_codegen_promote_slices.runes --emit-c /tmp/runes_asan_promote_slices.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_promote_slices.c $(RUNTIME_SRCS) -o /tmp/runes_asan_promote_slices
	ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_promote_slices >/dev/null
	./$(TARGET) src/tests/samples/core_codegen_promote_strings.runes --emit-c /tmp/runes_asan_promote_strings.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_promote_strings.c $(RUNTIME_SRCS) -o /tmp/runes_asan_promote_strings
	@test "$$(ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_promote_strings)" = "12 true"
	./$(TARGET) src/tests/samples/core_codegen_promote_closure.runes --emit-c /tmp/runes_asan_promote_closure.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_promote_closure.c $(RUNTIME_SRCS) -o /tmp/runes_asan_promote_closure
	@test "$$(ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_promote_closure)" = "42 45"
	./$(TARGET) src/tests/samples/core_codegen_unicode_strings.runes --emit-c /tmp/runes_asan_unicode_strings.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_unicode_strings.c $(RUNTIME_SRCS) -o /tmp/runes_asan_unicode_strings
	@test "$$(ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_unicode_strings)" = "13 true true 108 hé 界"
	./$(TARGET) src/tests/samples/core_codegen_std_text.runes --emit-c /tmp/runes_asan_std_text.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_text.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_text
	@test "$$(ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_std_text)" = "true true true true true true true"
	./$(TARGET) src/tests/samples/core_codegen_std_text_edges.runes --emit-c /tmp/runes_asan_std_text_edges.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_text_edges.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_text_edges
	@test "$$(ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_std_text_edges)" = "true true true true true true"
	./$(TARGET) src/tests/samples/core_codegen_std_text_external.runes --emit-c /tmp/runes_asan_std_text_external.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_text_external.c src/tests/fixtures/text_external_utf8.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_text_external
	@test "$$(ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_std_text_external)" = "true true"
	./$(TARGET) src/tests/samples/core_codegen_std_string.runes --emit-c /tmp/runes_asan_std_string.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_string.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_string
	@test "$$(ASAN_OPTIONS=detect_leaks=1 /tmp/runes_asan_std_string)" = "true"
	./$(TARGET) src/tests/samples/core_codegen_std_string_realms.runes --emit-c /tmp/runes_asan_std_string_realms.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_string_realms.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_string_realms
	@test "$$(ASAN_OPTIONS=detect_leaks=1 /tmp/runes_asan_std_string_realms)" = "true true true"
	./$(TARGET) src/tests/samples/core_codegen_std_string_failures.runes --emit-c /tmp/runes_asan_std_string_failures.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_string_failures.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_string_failures
	@test "$$(ASAN_OPTIONS=detect_leaks=1 /tmp/runes_asan_std_string_failures)" = "true true true true"
	./$(TARGET) src/tests/samples/core_codegen_std_format_integer.runes --emit-c /tmp/runes_asan_std_format_integer.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_format_integer.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_format_integer
	@test "$$(ASAN_OPTIONS=detect_leaks=1 /tmp/runes_asan_std_format_integer)" = "true"
	./$(TARGET) src/tests/samples/core_codegen_std_format_text.runes --emit-c /tmp/runes_asan_std_format_text.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_format_text.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_format_text
	@test "$$(ASAN_OPTIONS=detect_leaks=1 /tmp/runes_asan_std_format_text)" = "true"
	./$(TARGET) src/tests/samples/core_codegen_std_format_realms.runes --emit-c /tmp/runes_asan_std_format_realms.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_format_realms.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_format_realms
	@test "$$(ASAN_OPTIONS=detect_leaks=1 /tmp/runes_asan_std_format_realms)" = "true true true"
	./$(TARGET) src/tests/samples/core_codegen_std_format_failures.runes --emit-c /tmp/runes_asan_std_format_failures.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_format_failures.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_format_failures
	@test "$$(ASAN_OPTIONS=detect_leaks=1 /tmp/runes_asan_std_format_failures)" = "true true true"
	./$(TARGET) src/tests/samples/core_codegen_std_format_writer.runes --emit-c /tmp/runes_asan_std_format_writer.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_format_writer.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_format_writer
	@test "$$(ASAN_OPTIONS=detect_leaks=1 /tmp/runes_asan_std_format_writer)" = "true"
	./$(TARGET) src/tests/samples/core_codegen_std_parse.runes --emit-c /tmp/runes_asan_std_parse.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_parse.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_parse
	@test "$$(ASAN_OPTIONS=detect_leaks=1 /tmp/runes_asan_std_parse)" = "true"
	./$(TARGET) src/tests/samples/core_codegen_std_parse_failures.runes --emit-c /tmp/runes_asan_std_parse_failures.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_parse_failures.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_parse_failures
	@test "$$(ASAN_OPTIONS=detect_leaks=1 /tmp/runes_asan_std_parse_failures)" = "true"
	./$(TARGET) src/tests/samples/core_codegen_std_parse_realms.runes --emit-c /tmp/runes_asan_std_parse_realms.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_parse_realms.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_parse_realms
	@test "$$(ASAN_OPTIONS=detect_leaks=1 /tmp/runes_asan_std_parse_realms)" = "true true true"
	./$(TARGET) src/tests/samples/core_codegen_std_io_readers.runes --emit-c /tmp/runes_asan_std_io_readers.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_io_readers.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_io_readers
	@test "$$(ASAN_OPTIONS=detect_leaks=1 /tmp/runes_asan_std_io_readers)" = "true"
	./$(TARGET) src/tests/samples/core_codegen_std_io_buffered_writer.runes --emit-c /tmp/runes_asan_std_io_buffered_writer.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_io_buffered_writer.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_io_buffered_writer
	@test "$$(ASAN_OPTIONS=detect_leaks=1 /tmp/runes_asan_std_io_buffered_writer)" = "true"
	./$(TARGET) src/tests/samples/core_codegen_std_io_realms.runes --emit-c /tmp/runes_asan_std_io_realms.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_io_realms.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_io_realms
	@test "$$(ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_std_io_realms)" = "true true true"
	./$(TARGET) src/tests/samples/core_codegen_std_path.runes --emit-c /tmp/runes_asan_std_path.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_path.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_path
	@test "$$(ASAN_OPTIONS=detect_leaks=1 /tmp/runes_asan_std_path)" = "true"
	./$(TARGET) src/tests/samples/core_codegen_std_path_realms.runes --emit-c /tmp/runes_asan_std_path_realms.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_path_realms.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_path_realms
	@test "$$(ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_std_path_realms)" = "true true true"
	./$(TARGET) src/tests/samples/core_codegen_std_path_failures.runes --emit-c /tmp/runes_asan_std_path_failures.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_path_failures.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_path_failures
	@test "$$(ASAN_OPTIONS=detect_leaks=1 /tmp/runes_asan_std_path_failures)" = "true"
	./$(TARGET) src/tests/samples/core_codegen_std_fs.runes --emit-c /tmp/runes_asan_std_fs.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_fs.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_fs
	@tmp=$$(mktemp -d); actual=$$(cd "$$tmp" && ASAN_OPTIONS=detect_leaks=1 /tmp/runes_asan_std_fs); rmdir "$$tmp"; test "$$actual" = "true"
	./$(TARGET) src/tests/samples/core_codegen_std_fs_failures.runes --emit-c /tmp/runes_asan_std_fs_failures.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_fs_failures.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_fs_failures
	@tmp=$$(mktemp -d); actual=$$(cd "$$tmp" && ASAN_OPTIONS=detect_leaks=1 /tmp/runes_asan_std_fs_failures); rmdir "$$tmp"; test "$$actual" = "true true"
	./$(TARGET) src/tests/samples/core_codegen_std_fs_realms.runes --emit-c /tmp/runes_asan_std_fs_realms.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_fs_realms.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_fs_realms
	@tmp=$$(mktemp -d); actual=$$(cd "$$tmp" && ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_std_fs_realms); rmdir "$$tmp"; test "$$actual" = "true true true"
	./$(TARGET) src/tests/samples/core_codegen_std_fs_fake.runes --emit-c /tmp/runes_asan_std_fs_fake.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_fs_fake.c src/tests/fixtures/fs_fake_syscall.c src/runtime.c src/utils/arena.c -o /tmp/runes_asan_std_fs_fake
	@test "$$(ASAN_OPTIONS=detect_leaks=1 /tmp/runes_asan_std_fs_fake)" = "true"
	./$(TARGET) src/tests/samples/core_codegen_std_fs_descriptors.runes --emit-c /tmp/runes_asan_std_fs_descriptors.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_fs_descriptors.c src/tests/fixtures/fs_fd_count.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_fs_descriptors
	@tmp=$$(mktemp -d); actual=$$(cd "$$tmp" && ASAN_OPTIONS=detect_leaks=1 /tmp/runes_asan_std_fs_descriptors); rmdir "$$tmp"; test "$$actual" = "true"
	./$(TARGET) src/tests/samples/core_codegen_regional_fallible_cleanup.runes --emit-c /tmp/runes_asan_regional_cleanup.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_regional_cleanup.c $(RUNTIME_SRCS) -o /tmp/runes_asan_regional_cleanup
	@test "$$(ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_regional_cleanup)" = "42 -1 0 0"
	./$(TARGET) src/tests/samples/core_codegen_gc_graph.runes --emit-c /tmp/runes_asan_gc_graph.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_gc_graph.c $(RUNTIME_SRCS) -o /tmp/runes_asan_gc_graph
	@test "$$(ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_gc_graph)" = "1 2 3 3"
	./$(TARGET) src/tests/samples/core_codegen_gc_typed_sequence.runes --emit-c /tmp/runes_asan_gc_typed_sequence.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_gc_typed_sequence.c $(RUNTIME_SRCS) -o /tmp/runes_asan_gc_typed_sequence
	@test "$$(ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_gc_typed_sequence)" = "42 2"
	./$(TARGET) src/tests/samples/core_codegen_gc_temporaries.runes --emit-c /tmp/runes_asan_gc_temporaries.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_gc_temporaries.c $(RUNTIME_SRCS) -o /tmp/runes_asan_gc_temporaries
	@test "$$(ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_gc_temporaries)" = "42 3"
	./$(TARGET) src/tests/samples/core_codegen_gc_control_bindings.runes --emit-c /tmp/runes_asan_gc_control_bindings.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_gc_control_bindings.c $(RUNTIME_SRCS) -o /tmp/runes_asan_gc_control_bindings
	@test "$$(ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_gc_control_bindings)" = "42 43"
	./$(TARGET) src/tests/samples/core_codegen_promote_gc.runes --emit-c /tmp/runes_asan_promote_gc.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_promote_gc.c $(RUNTIME_SRCS) -o /tmp/runes_asan_promote_gc
	@test "$$(ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_promote_gc)" = "true true 42 2"
	./$(TARGET) src/tests/samples/core_codegen_promote_gc_slice.runes --emit-c /tmp/runes_asan_promote_gc_slice.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_promote_gc_slice.c $(RUNTIME_SRCS) -o /tmp/runes_asan_promote_gc_slice
	@test "$$(ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_promote_gc_slice)" = "true 42 3"
	./$(TARGET) src/tests/samples/core_codegen_gc_move_closure.runes --emit-c /tmp/runes_asan_gc_move_closure.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_gc_move_closure.c $(RUNTIME_SRCS) -o /tmp/runes_asan_gc_move_closure
	@test "$$(ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_gc_move_closure)" = "42"
	./$(TARGET) src/tests/samples/core_codegen_realm_overload_allocation.runes --emit-c /tmp/runes_asan_realm_overload_allocation.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_realm_overload_allocation.c $(RUNTIME_SRCS) -o /tmp/runes_asan_realm_overload_allocation
	@test "$$(ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_realm_overload_allocation)" = "11 22 33"
	./$(TARGET) src/tests/samples/core_codegen_realm_overload_methods.runes --emit-c /tmp/runes_asan_realm_overload_methods.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_realm_overload_methods.c $(RUNTIME_SRCS) -o /tmp/runes_asan_realm_overload_methods
	@test "$$(ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_realm_overload_methods)" = "37 48 59 70 70"
	./$(TARGET) src/tests/samples/core_codegen_realm_type_layouts.runes --emit-c /tmp/runes_asan_realm_type_layouts.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_realm_type_layouts.c $(RUNTIME_SRCS) -o /tmp/runes_asan_realm_type_layouts
	@test "$$(ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_realm_type_layouts)" = "18 36 100 300 40"
	./$(TARGET) src/tests/samples/core_codegen_realm_storage.runes --emit-c /tmp/runes_asan_realm_storage.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_realm_storage.c $(RUNTIME_SRCS) -o /tmp/runes_asan_realm_storage
	@test "$$(ASAN_OPTIONS=detect_leaks=0 /tmp/runes_asan_realm_storage)" = "60 15 42 true 7 8 123 true"
	./$(TARGET) src/tests/samples/core_codegen_std_vec.runes --emit-c /tmp/runes_asan_std_vec.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_std_vec.c $(RUNTIME_SRCS) -o /tmp/runes_asan_std_vec
	@test "$$(ASAN_OPTIONS=detect_leaks=1 /tmp/runes_asan_std_vec)" = "true true true true true true"
	./$(TARGET) src/tests/samples/core_codegen_associated_methods.runes --emit-c /tmp/runes_asan_associated_methods.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_associated_methods.c $(RUNTIME_SRCS) -o /tmp/runes_asan_associated_methods
	@test "$$(ASAN_OPTIONS=detect_leaks=1 /tmp/runes_asan_associated_methods)" = "41 42 43 99 10 20 30 1 1 2"
	./$(TARGET) src/tests/samples/core_codegen_allocate_dynamic.runes --emit-c /tmp/runes_asan_allocate_dynamic.c
	$(CC) -Isrc -std=c11 -Wall -Wextra -g -fsanitize=address,undefined -fno-omit-frame-pointer /tmp/runes_asan_allocate_dynamic.c $(RUNTIME_SRCS) -o /tmp/runes_asan_allocate_dynamic
	@test "$$(ASAN_OPTIONS=detect_leaks=1 /tmp/runes_asan_allocate_dynamic)" = "77 88 true"

test-sanitize: test-runtime-sanitize
	$(CC) $(CFLAGS) -fsanitize=address,undefined -fno-omit-frame-pointer $(CORE_SRCS) $(MAIN_SRC) -o /tmp/runes_sanitize
	@failures=0; for f in src/tests/samples/*.runes; do \
		if head -1 "$$f" | grep -q '^-- EXPECT FAIL: '; then context="$$f"; \
		elif ./$(TARGET) "$$f" >/dev/null 2>&1; then context="$$f"; \
		else context="src/tests/fixtures/sample_prelude.runes $$f"; fi; \
		ASAN_OPTIONS=detect_leaks=0 /tmp/runes_sanitize $$context >/tmp/runes_sanitize.out 2>&1 || true; \
		if grep -Eq 'AddressSanitizer|runtime error:' /tmp/runes_sanitize.out; then \
			echo "sanitizer failure: $$f"; sed -n '1,20p' /tmp/runes_sanitize.out; failures=$$((failures + 1)); \
		fi; \
	done; test $$failures -eq 0

fuzz-build:
	clang -Isrc -std=c11 -g -O1 -fno-omit-frame-pointer \
		-fsanitize=fuzzer,address,undefined $(FUZZ_SRCS) -o $(FUZZ_FRONTEND)

fuzz-smoke: fuzz-build
	@corpus=$$(mktemp -d /tmp/runes-fuzz-corpus.XXXXXX); \
		cp -R src/tests/fuzz_corpus/. "$$corpus"; \
		ASAN_OPTIONS=detect_leaks=0 $(FUZZ_FRONTEND) -runs=500 \
		-max_len=4096 -timeout=2 -artifact_prefix=/tmp/runes-fuzz-artifact- \
		"$$corpus"

fuzz: fuzz-build
	$(FUZZ_FRONTEND) -max_len=65536 -timeout=5 src/tests/fuzz_corpus

clean:
	rm -f $(TARGET) $(LSP_TARGET) lexer_test.exe *.o

debug: CFLAGS += -DDEBUG
debug: $(TARGET)

.PHONY: test-native test-cross test-verify
test-native: $(TARGET)
	@mkdir -p build
	$(CC) $(CFLAGS) src/tests/targets_test.c src/target.c -o build/targets_test
	./build/targets_test
	python3 src/tests/host_test.py ./$(TARGET)
	python3 src/tests/native_test.py ./vyrun

test-cross: $(TARGET)
	python3 src/tests/native_cross_test.py ./vyrun

test-verify: $(TARGET)
	python3 src/tests/verify_test.py --replay -v

.PHONY: test-native-inventory
test-native-inventory: $(TARGET)
	python3 src/tests/native_inventory.py
