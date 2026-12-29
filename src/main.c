#define _XOPEN_SOURCE 700

#include "ast.h"
#include "codegen.h"
#include "host.h"
#include "lexer.h"
#include "monomorphize.h"
#include "native.h"
#include "parser.h"
#include "project.h"
#include "reachability.h"
#include "resolver.h"
#include "symbol_table.h"
#include "target.h"
#include "typecheck.h"
#include "utils/strtab.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif

typedef struct {
  bool lex_only;
  bool parse_only;
  bool dump_ast;
  bool with_prelude;
  bool no_prelude;
  bool project_info;
  bool target_info;
  const char *emit_c_filename;
  const char *emit_ir_filename;
  const char *project_filename;
  const char *stdlib_path;
  const char *target_name;
  const char **filenames;
  int file_count;
  const char **module_paths;
  int module_path_count;
} Config;

typedef struct {
  Arena *arena;
  StrTab *strtab;
  char **sources;
  char **paths;
  AstNode **programs;
  bool *loading;
  size_t file_count;
  size_t file_capacity;
  const char **module_paths;
  size_t module_path_count;
  const RunesTarget *target;
  bool defer_external_modules;
  bool had_error;
} SourceLoader;

static void source_loader_oom(SourceLoader *loader) {
  if (!loader->had_error)
    fprintf(stderr, "Out of memory while loading Runes source files\n");
  loader->had_error = true;
}

static void cfg_error(SourceLoader *loader, const char *path, AstNode *node,
                      const char *message) {
  fprintf(stderr, "[Cfg Error] %s:%u:%u: %s\n", path, node ? node->line : 0,
          node ? node->col : 0, message);
  loader->had_error = true;
}

static bool cfg_string_equals(AstNode *node, const char *expected) {
  return node && node->kind == AST_STRING_LITERAL &&
         node->as.string_literal.length == strlen(expected) &&
         memcmp(node->as.string_literal.value, expected,
                node->as.string_literal.length) == 0;
}

static bool evaluate_cfg(SourceLoader *loader, const char *path, AstNode *expr,
                         bool *value) {
  if (!expr) {
    cfg_error(loader, path, expr, "#[cfg] requires a predicate");
    return false;
  }

  if (expr->kind == AST_IDENTIFIER) {
    if (strcmp(expr->as.identifier.name, "hosted") == 0) {
      *value = loader->target->hosted;
      return true;
    }
    if (strcmp(expr->as.identifier.name, "freestanding") == 0) {
      *value = !loader->target->hosted;
      return true;
    }
    cfg_error(loader, path, expr, "unknown bare #[cfg] predicate");
    return false;
  }

  AstNode *left = NULL;
  AstNode *right = NULL;
  if (expr->kind == AST_ASSIGN) {
    left = expr->as.assign.target;
    right = expr->as.assign.value;
  } else if (expr->kind == AST_BINARY_EXPR &&
             expr->as.binary.op == TOKEN_EQ_EQ) {
    left = expr->as.binary.left;
    right = expr->as.binary.right;
  }
  if (left || right) {
    if (!left || left->kind != AST_IDENTIFIER ||
        !right || right->kind != AST_STRING_LITERAL) {
      cfg_error(loader, path, expr,
                "#[cfg] target predicates require a string value");
      return false;
    }
    const char *actual = NULL;
    if (strcmp(left->as.identifier.name, "target_arch") == 0)
      actual = runes_target_arch_name(loader->target);
    else if (strcmp(left->as.identifier.name, "target_os") == 0)
      actual = runes_target_os_name(loader->target);
    else if (strcmp(left->as.identifier.name, "target_env") == 0)
      actual = runes_target_env_name(loader->target);
    else {
      cfg_error(loader, path, left, "unknown #[cfg] target property");
      return false;
    }
    *value = cfg_string_equals(right, actual);
    return true;
  }

  if (expr->kind == AST_CALL_EXPR &&
      expr->as.call.callee &&
      expr->as.call.callee->kind == AST_IDENTIFIER) {
    const char *name = expr->as.call.callee->as.identifier.name;
    AstNode *argument = expr->as.call.args;
    if (strcmp(name, "not") == 0) {
      if (!argument || argument->next) {
        cfg_error(loader, path, expr, "#[cfg] not(...) takes one predicate");
        return false;
      }
      bool inner = false;
      if (!evaluate_cfg(loader, path, argument, &inner))
        return false;
      *value = !inner;
      return true;
    }
    if (strcmp(name, "all") == 0 || strcmp(name, "any") == 0) {
      if (!argument) {
        cfg_error(loader, path, expr,
                  "#[cfg] all(...) and any(...) require predicates");
        return false;
      }
      bool all = strcmp(name, "all") == 0;
      bool aggregate = all;
      for (; argument; argument = argument->next) {
        bool item = false;
        if (!evaluate_cfg(loader, path, argument, &item))
          return false;
        aggregate = all ? aggregate && item : aggregate || item;
      }
      *value = aggregate;
      return true;
    }
  }

  cfg_error(loader, path, expr, "invalid #[cfg] predicate");
  return false;
}

static void set_kind_attrs(AstNode *node, Attr *attrs) {
  switch (node->kind) {
  case AST_FUNC_DECL:
    node->as.func_decl.attrs = attrs;
    break;
  case AST_VAR_DECL:
    node->as.var_decl.attrs = attrs;
    break;
  case AST_TYPE_DECL:
    node->as.type_decl.attrs = attrs;
    break;
  case AST_EXTERN_DECL:
    node->as.extern_decl.attrs = attrs;
    break;
  default:
    break;
  }
}

static bool declaration_cfg_enabled(SourceLoader *loader, const char *path,
                                    AstNode *node, bool *enabled) {
  Attr *cfg = NULL;
  Attr **link = &node->decl_attrs;
  while (*link) {
    Attr *attribute = *link;
    if (strcmp(attribute->name, "cfg") != 0) {
      link = &attribute->next;
      continue;
    }
    if (cfg) {
      cfg_error(loader, path, node, "duplicate #[cfg] attribute");
      return false;
    }
    cfg = attribute;
    *link = attribute->next;
  }
  set_kind_attrs(node, node->decl_attrs);
  if (!cfg) {
    *enabled = true;
    return true;
  }
  return evaluate_cfg(loader, path, cfg->arg, enabled);
}

static bool prune_cfg_list(SourceLoader *loader, const char *path,
                           AstNode **head);

static bool prune_cfg_children(SourceLoader *loader, const char *path,
                               AstNode *node) {
  switch (node->kind) {
  case AST_MOD_DECL:
    return prune_cfg_list(loader, path, &node->as.mod_decl.declarations);
  case AST_FUNC_DECL:
    if (node->as.func_decl.body)
      return prune_cfg_children(loader, path, node->as.func_decl.body);
    return true;
  case AST_BLOCK:
    return prune_cfg_list(loader, path, &node->as.block.statements);
  case AST_UNSAFE_BLOCK:
    return prune_cfg_children(loader, path, node->as.unsafe_block.body);
  default:
    return true;
  }
}

static bool prune_cfg_list(SourceLoader *loader, const char *path,
                           AstNode **head) {
  AstNode **link = head;
  while (*link) {
    AstNode *node = *link;
    bool enabled = true;
    if (!declaration_cfg_enabled(loader, path, node, &enabled))
      return false;
    if (!enabled) {
      *link = node->next;
      node->next = NULL;
      continue;
    }
    if (!prune_cfg_children(loader, path, node))
      return false;
    link = &node->next;
  }
  return true;
}

static char *path_join(const char *left, const char *right) {
  size_t left_length = strlen(left);
  size_t right_length = strlen(right);
  bool separator = left_length && left[left_length - 1] != '/';
  if (left_length > SIZE_MAX - right_length - (separator ? 2 : 1))
    return NULL;
  char *result = malloc(left_length + right_length + (separator ? 2 : 1));
  if (!result)
    return NULL;
  memcpy(result, left, left_length);
  size_t offset = left_length;
  if (separator)
    result[offset++] = '/';
  memcpy(result + offset, right, right_length + 1);
  return result;
}

static bool regular_file_exists(const char *path) {
  struct stat status;
  return stat(path, &status) == 0 && S_ISREG(status.st_mode);
}

static bool source_loader_record(SourceLoader *loader, char *path,
                                 char *source) {
  if (loader->file_count == loader->file_capacity) {
    size_t next = loader->file_capacity ? loader->file_capacity * 2 : 8;
    if (next < loader->file_capacity || next > SIZE_MAX / sizeof(char *))
      return false;
    char **sources = realloc(loader->sources, next * sizeof(char *));
    if (!sources)
      return false;
    loader->sources = sources;
    char **paths = realloc(loader->paths, next * sizeof(char *));
    if (!paths)
      return false;
    loader->paths = paths;
    AstNode **programs = realloc(loader->programs, next * sizeof(AstNode *));
    if (!programs)
      return false;
    loader->programs = programs;
    bool *loading = realloc(loader->loading, next * sizeof(bool));
    if (!loading)
      return false;
    loader->loading = loading;
    loader->file_capacity = next;
  }
  loader->paths[loader->file_count] = path;
  loader->sources[loader->file_count] = source;
  loader->programs[loader->file_count] = NULL;
  loader->loading[loader->file_count] = true;
  loader->file_count++;
  return true;
}

static int source_loader_index(const SourceLoader *loader, const char *path) {
  for (size_t i = 0; i < loader->file_count; i++)
    if (strcmp(loader->paths[i], path) == 0)
      return (int)i;
  return -1;
}

static AstNode *load_source_program(SourceLoader *loader, const char *path,
                                    const char *module_base);

static char *read_source_file(const char *path, bool *had_error) {
  FILE *file = fopen(path, "rb");
  if (!file) {
    perror(path);
    *had_error = true;
    return NULL;
  }
  if (fseek(file, 0, SEEK_END) != 0) {
    perror("fseek");
    fclose(file);
    *had_error = true;
    return NULL;
  }
  long size = ftell(file);
  if (size < 0 || fseek(file, 0, SEEK_SET) != 0) {
    perror("ftell/fseek");
    fclose(file);
    *had_error = true;
    return NULL;
  }
  char *source = malloc((size_t)size + 1);
  if (!source) {
    fclose(file);
    fprintf(stderr, "Out of memory while reading %s\n", path);
    *had_error = true;
    return NULL;
  }
  size_t bytes_read = fread(source, 1, (size_t)size, file);
  fclose(file);
  if (bytes_read != (size_t)size) {
    fprintf(stderr, "Could not read all of %s\n", path);
    free(source);
    *had_error = true;
    return NULL;
  }
  source[size] = '\0';
  return source;
}

typedef struct {
  char *source_path;
  char *child_base;
} ModuleLocation;

/* A module has one definition, including across legacy and new suffixes.
 * Accumulate candidates for both name.<ext> and name/mod.<ext>. */
static bool find_source(SourceLoader *loader, const char *name,
                        const char *directory, const char *stem, char **found) {
  static const char extensions[][sizeof(".runes")] = {".vyr", ".runes"};
  size_t length = strlen(stem);
  char *filename = length <= SIZE_MAX - sizeof(".runes")
                       ? malloc(length + sizeof(".runes"))
                       : NULL;
  if (!filename) {
    source_loader_oom(loader);
    return false;
  }
  memcpy(filename, stem, length);
  for (size_t i = 0; i < sizeof(extensions) / sizeof(extensions[0]); i++) {
    memcpy(filename + length, extensions[i], sizeof(extensions[i]));
    char *path = path_join(directory, filename);
    if (!path) {
      free(filename);
      source_loader_oom(loader);
      return false;
    }
    if (!regular_file_exists(path)) {
      free(path);
      continue;
    }
    if (*found) {
      fprintf(stderr, "Module '%s' is ambiguous: both %s and %s exist\n",
              name, *found, path);
      loader->had_error = true;
      free(path);
      free(filename);
      return false;
    }
    *found = path;
  }
  free(filename);
  return true;
}

static int locate_module_in_directory(SourceLoader *loader, const char *name,
                                      const char *base,
                                      ModuleLocation *location) {
  char *directory = path_join(base, name);
  char *source = NULL;
  if (!directory) {
    source_loader_oom(loader);
    return -1;
  }
  if (!find_source(loader, name, base, name, &source) ||
      !find_source(loader, name, directory, "mod", &source)) {
    free(directory);
    free(source);
    return -1;
  }
  if (!source) {
    free(directory);
    return 0;
  }
  location->source_path = source;
  location->child_base = directory;
  return 1;
}

static bool locate_module(SourceLoader *loader, const char *name,
                          const char *module_base, ModuleLocation *location) {
  memset(location, 0, sizeof(*location));
  int local = locate_module_in_directory(loader, name, module_base, location);
  if (local < 0)
    return false;
  if (local > 0)
    return true;

  for (size_t i = 0; i < loader->module_path_count; i++) {
    ModuleLocation candidate = {0};
    int found = locate_module_in_directory(loader, name,
                                           loader->module_paths[i], &candidate);
    if (found < 0) {
      free(location->source_path);
      free(location->child_base);
      return false;
    }
    if (!found)
      continue;
    if (location->source_path) {
      fprintf(stderr,
              "Module '%s' is ambiguous across module roots: %s and %s\n", name,
              location->source_path, candidate.source_path);
      loader->had_error = true;
      free(candidate.source_path);
      free(candidate.child_base);
      free(location->source_path);
      free(location->child_base);
      location->source_path = NULL;
      location->child_base = NULL;
      return false;
    }
    *location = candidate;
  }
  if (!location->source_path) {
    fprintf(stderr, "Module '%s' not found from %s", name, module_base);
    if (loader->module_path_count) {
      fprintf(stderr, " or configured module roots:");
      for (size_t i = 0; i < loader->module_path_count; i++)
        fprintf(stderr, " %s", loader->module_paths[i]);
    }
    fputc('\n', stderr);
    loader->had_error = true;
    return false;
  }
  return true;
}

static bool load_external_modules(SourceLoader *loader, AstNode *declaration,
                                  const char *module_base) {
  for (; declaration; declaration = declaration->next) {
    if (declaration->kind != AST_MOD_DECL)
      continue;
    const char *name = declaration->as.mod_decl.name;
    char *directory = path_join(module_base, name);
    if (!directory) {
      source_loader_oom(loader);
      return false;
    }

    if (declaration->as.mod_decl.is_external) {
      ModuleLocation location;
      if (!locate_module(loader, name, module_base, &location)) {
        free(directory);
        return false;
      }
      char *canonical = runes_host_realpath(location.source_path);
      if (!canonical) {
        perror("realpath");
        loader->had_error = true;
        free(location.source_path);
        free(location.child_base);
        free(directory);
        return false;
      }
      AstNode *program =
          load_source_program(loader, canonical, location.child_base);
      if (!program) {
        free(canonical);
        free(location.source_path);
        free(location.child_base);
        free(directory);
        return false;
      }
      declaration->as.mod_decl.declarations = program->as.program.declarations;
      declaration->as.mod_decl.is_external = false;
      free(canonical);
      free(location.source_path);
      free(location.child_base);
    } else if (!load_external_modules(
                   loader, declaration->as.mod_decl.declarations, directory)) {
      free(directory);
      return false;
    }
    free(directory);
  }
  return true;
}

static AstNode *load_source_program(SourceLoader *loader, const char *path,
                                    const char *module_base) {
  int existing = source_loader_index(loader, path);
  if (existing >= 0) {
    if (loader->loading[existing]) {
      fprintf(stderr, "Cyclic module dependency:");
      for (size_t i = (size_t)existing; i < loader->file_count; i++)
        if (loader->loading[i])
          fprintf(stderr, " %s ->", loader->paths[i]);
      fprintf(stderr, " %s\n", path);
      loader->had_error = true;
      return NULL;
    }
    return loader->programs[existing];
  }
  char *source = read_source_file(path, &loader->had_error);
  if (!source)
    return NULL;
  char *stored_path = strdup(path);
  if (!stored_path || !source_loader_record(loader, stored_path, source)) {
    source_loader_oom(loader);
    free(stored_path);
    free(source);
    return NULL;
  }

  Lexer lexer;
  lexer_init(&lexer, source, loader->strtab);
  Parser parser;
  parser_init(&parser, &lexer, loader->arena, path, source);
  AstNode *program = parser_parse(&parser);
  if (parser.had_error) {
    fprintf(stderr, "Compilation failed in %s with %d error(s)\n", path,
            parser.error_count);
    loader->had_error = true;
    return NULL;
  }
  if (!prune_cfg_list(loader, path, &program->as.program.declarations))
    return NULL;
  size_t index = loader->file_count - 1;
  loader->programs[index] = program;
  if (!loader->defer_external_modules &&
      !load_external_modules(loader, program->as.program.declarations,
                             module_base))
    return NULL;
  loader->loading[index] = false;
  return program;
}

static void print_usage(const char *prog) {
  fprintf(stderr, "Usage: %s [options] [filename] [additional_files...]\n",
          prog);
  fprintf(stderr, "Options:\n");
  fprintf(stderr, "  --lex-only    Only run the lexer and dump tokens\n");
  fprintf(stderr, "  --parse-only  Only run the parser and check syntax\n");
  fprintf(stderr, "  --dump-ast    Parse and dump the Abstract Syntax Tree\n");
  fprintf(stderr, "  --emit-ir FILE Emit LLVM IR for native compilation\n");
  fprintf(stderr, "  --emit-c FILE Emit C after successful analysis\n");
  fprintf(stderr, "  --project FILE Use an explicit vyrun.toml or runes.toml manifest\n");
  fprintf(stderr, "  --module-path DIR Add a module search root\n");
  fprintf(stderr, "  --stdlib DIR Use DIR as the standard library root\n");
  fprintf(stderr, "  --target TRIPLE Select the compilation target\n");
  fprintf(stderr, "  --prelude Load the standard runtime declarations\n");
  fprintf(stderr, "  --no-prelude Do not load runtime declarations\n");
  fprintf(stderr, "  --project-info Print resolved project configuration\n");
  fprintf(stderr, "  --target-info Print the resolved target triple\n");
  fprintf(stderr, "  --host-info   Print the host triple without loading a project\n");
}

static Config parse_args(int argc, char **argv) {
  Config config = {0};
  config.filenames = malloc(sizeof(const char *) * argc);
  config.module_paths = malloc(sizeof(const char *) * argc);
  if (!config.filenames || !config.module_paths) {
    fprintf(stderr, "Out of memory while parsing command-line arguments\n");
    exit(1);
  }
  for (int i = 1; i < argc; i++) {
    if (strcmp(argv[i], "--lex-only") == 0) {
      config.lex_only = true;
    } else if (strcmp(argv[i], "--parse-only") == 0) {
      config.parse_only = true;
    } else if (strcmp(argv[i], "--dump-ast") == 0) {
      config.dump_ast = true;
    } else if (strcmp(argv[i], "--prelude") == 0) {
      config.with_prelude = true;
    } else if (strcmp(argv[i], "--no-prelude") == 0) {
      config.no_prelude = true;
    } else if (strcmp(argv[i], "--project-info") == 0) {
      config.project_info = true;
    } else if (strcmp(argv[i], "--target-info") == 0) {
      config.target_info = true;
    } else if (strcmp(argv[i], "--emit-ir") == 0) {
      if (++i >= argc) {
        fprintf(stderr, "--emit-ir requires an output filename\n");
        exit(1);
      }
      config.emit_ir_filename = argv[i];
    } else if (strcmp(argv[i], "--emit-c") == 0) {
      if (i + 1 >= argc) {
        fprintf(stderr, "--emit-c requires an output filename\n");
        print_usage(argv[0]);
        exit(1);
      }
      config.emit_c_filename = argv[++i];
    } else if (strcmp(argv[i], "--project") == 0) {
      if (i + 1 >= argc) {
        fprintf(stderr, "--project requires a manifest filename\n");
        exit(1);
      }
      config.project_filename = argv[++i];
    } else if (strcmp(argv[i], "--module-path") == 0) {
      if (i + 1 >= argc) {
        fprintf(stderr, "--module-path requires a directory\n");
        exit(1);
      }
      config.module_paths[config.module_path_count++] = argv[++i];
    } else if (strcmp(argv[i], "--stdlib") == 0) {
      if (i + 1 >= argc) {
        fprintf(stderr, "--stdlib requires a directory\n");
        exit(1);
      }
      config.stdlib_path = argv[++i];
    } else if (strcmp(argv[i], "--target") == 0) {
      if (i + 1 >= argc) {
        fprintf(stderr, "--target requires a target triple\n");
        exit(1);
      }
      config.target_name = argv[++i];
    } else if (argv[i][0] == '-') {
      fprintf(stderr, "Unknown option: %s\n", argv[i]);
      print_usage(argv[0]);
      exit(1);
    } else {
      config.filenames[config.file_count++] = argv[i];
    }
  }
  if (config.emit_ir_filename && config.emit_c_filename) {
    fprintf(stderr, "--emit-ir and --emit-c are mutually exclusive\n");
    exit(1);
  }
  if (config.with_prelude && config.no_prelude) {
    fprintf(stderr, "--prelude and --no-prelude cannot be used together\n");
    exit(1);
  }
  return config;
}

static bool directory_contains(const char *directory, const char *filename) {
  char *path = path_join(directory, filename);
  bool exists = path && regular_file_exists(path);
  free(path);
  return exists;
}

static char *canonical_stdlib_candidate(const char *candidate) {
  char *canonical = runes_host_realpath(candidate);
  if (!canonical)
    return NULL;
  if (!directory_contains(canonical, "mod.vyr") &&
      !directory_contains(canonical, "mod.runes")) {
    free(canonical);
    return NULL;
  }
  return canonical;
}

static char *discover_stdlib(const Config *config, const char *executable) {
  if (config->stdlib_path) {
    char *result = canonical_stdlib_candidate(config->stdlib_path);
    if (!result)
      fprintf(stderr, "Invalid standard library directory: %s\n",
              config->stdlib_path);
    return result;
  }
  const char *environment = getenv("RUNES_STDLIB");
  if (environment && *environment) {
    char *result = canonical_stdlib_candidate(environment);
    if (!result)
      fprintf(stderr, "Invalid RUNES_STDLIB directory: %s\n", environment);
    return result;
  }
  char *canonical_executable = runes_host_executable_path(executable);
  if (!canonical_executable)
    return NULL;
  char *binary_directory = runes_host_path_directory(canonical_executable);
  free(canonical_executable);
  if (!binary_directory)
    return NULL;
  char *development = path_join(binary_directory, "src/std");
  char *installed = path_join(binary_directory, "../lib/runes/std");
  free(binary_directory);
  char *result = development ? canonical_stdlib_candidate(development) : NULL;
  if (!result && installed)
    result = canonical_stdlib_candidate(installed);
  free(development);
  free(installed);
  return result;
}

static bool append_unique_module_path(char **paths, size_t *count,
                                      char *canonical) {
  if (!canonical)
    return false;
  for (size_t i = 0; i < *count; i++) {
    if (strcmp(paths[i], canonical) == 0) {
      free(canonical);
      return true;
    }
  }
  paths[(*count)++] = canonical;
  return true;
}

static bool path_is_within_directory(const char *path, const char *directory) {
  if (!path || !directory)
    return false;
  size_t directory_length = strlen(directory);
  while (directory_length > 1 && directory[directory_length - 1] == '/')
    directory_length--;
  return strncmp(path, directory, directory_length) == 0 &&
         (path[directory_length] == '/' || path[directory_length] == '\0');
}

static bool append_program_declarations(AstNode **program,
                                        AstNode ***next_declaration,
                                        AstNode *addition) {
  if (!addition || addition->kind != AST_PROGRAM)
    return false;
  if (!*program)
    *program = addition;
  else if (*next_declaration)
    **next_declaration = addition->as.program.declarations;
  *next_declaration = &(*program)->as.program.declarations;
  while (**next_declaration)
    *next_declaration = &(**next_declaration)->next;
  return true;
}

static AstNode *load_named_root_module(SourceLoader *loader, Arena *arena,
                                       const char *name, const char *root,
                                       bool defer_children) {
  char *module_file = NULL;
  char *module_base = NULL;
  if (regular_file_exists(root)) {
    module_file = strdup(root);
    module_base = runes_host_path_directory(root);
  } else {
    if (!find_source(loader, name, root, "mod", &module_file)) {
      free(module_file);
      return NULL;
    }
    module_base = strdup(root);
  }
  if (!module_file || !module_base || !regular_file_exists(module_file)) {
    fprintf(stderr, "Module dependency '%s' has no mod.vyr or mod.runes at %s\n", name,
            root);
    free(module_file);
    free(module_base);
    loader->had_error = true;
    return NULL;
  }
  char *canonical = runes_host_realpath(module_file);
  free(module_file);
  if (!canonical) {
    perror("realpath");
    free(module_base);
    loader->had_error = true;
    return NULL;
  }
  bool saved_defer = loader->defer_external_modules;
  loader->defer_external_modules = defer_children;
  AstNode *loaded = load_source_program(loader, canonical, module_base);
  loader->defer_external_modules = saved_defer;
  free(canonical);
  free(module_base);
  if (!loaded)
    return NULL;
  const char *interned_name = strtab_intern(loader->strtab, name, strlen(name));
  AstNode *module = ast_new_mod_decl(arena, true, interned_name,
                                     loaded->as.program.declarations);
  module->as.mod_decl.is_external = false;
  AstNode *wrapper = ast_new_program(arena, module);
  return wrapper;
}

static bool materialize_std_child(SourceLoader *loader, AstNode *standard,
                                  const char *root, const char *name,
                                  bool *changed) {
  if (!standard || standard->kind != AST_MOD_DECL || !name)
    return true;
  AstNode *child = standard->as.mod_decl.declarations;
  while (child &&
         (child->kind != AST_MOD_DECL ||
          strcmp(child->as.mod_decl.name, name) != 0))
    child = child->next;
  if (!child || !child->as.mod_decl.is_external)
    return true;

  ModuleLocation location;
  if (!locate_module(loader, name, root, &location))
    return false;
  char *canonical = runes_host_realpath(location.source_path);
  if (!canonical) {
    perror("realpath");
    loader->had_error = true;
    free(location.source_path);
    free(location.child_base);
    return false;
  }
  bool saved_defer = loader->defer_external_modules;
  loader->defer_external_modules = false;
  AstNode *loaded =
      load_source_program(loader, canonical, location.child_base);
  loader->defer_external_modules = saved_defer;
  free(canonical);
  free(location.source_path);
  free(location.child_base);
  if (!loaded)
    return false;
  child->as.mod_decl.declarations = loaded->as.program.declarations;
  child->as.mod_decl.is_external = false;
  *changed = true;
  return true;
}

static bool scan_std_references(SourceLoader *loader, AstNode *standard,
                                const char *root, AstNode *node,
                                bool *changed);

static bool scan_std_reference_list(SourceLoader *loader, AstNode *standard,
                                    const char *root, AstNode *node,
                                    bool *changed) {
  for (; node; node = node->next)
    if (!scan_std_references(loader, standard, root, node, changed))
      return false;
  return true;
}

static bool scan_std_field_reference(SourceLoader *loader, AstNode *standard,
                                     const char *root, AstNode *field,
                                     bool *changed) {
  if (!field || field->kind != AST_FIELD_EXPR)
    return true;
  AstNode *target = field->as.field.target;
  if (target && target->kind == AST_IDENTIFIER &&
      strcmp(target->as.identifier.name, "std") == 0)
    return materialize_std_child(loader, standard, root,
                                 field->as.field.field, changed);
  return scan_std_field_reference(loader, standard, root, target, changed);
}

static bool scan_std_references(SourceLoader *loader, AstNode *standard,
                                const char *root, AstNode *node,
                                bool *changed) {
  if (!node)
    return true;
  switch (node->kind) {
  case AST_PROGRAM:
    return scan_std_reference_list(loader, standard, root,
                                   node->as.program.declarations, changed);
  case AST_MOD_DECL:
    return scan_std_reference_list(loader, standard, root,
                                   node->as.mod_decl.declarations, changed);
  case AST_USE_DECL: {
    AstNode *first = node->as.use_decl.path;
    AstNode *second = first ? first->next : NULL;
    if (first && second && first->kind == AST_IDENTIFIER &&
        second->kind == AST_IDENTIFIER &&
        strcmp(first->as.identifier.name, "std") == 0)
      return materialize_std_child(loader, standard, root,
                                   second->as.identifier.name, changed);
    return true;
  }
  case AST_FUNC_DECL:
    return scan_std_reference_list(loader, standard, root,
                                   node->as.func_decl.params, changed) &&
           scan_std_references(loader, standard, root,
                               node->as.func_decl.ret_type, changed) &&
           scan_std_references(loader, standard, root,
                               node->as.func_decl.body, changed);
  case AST_METHOD_DECL:
    return scan_std_reference_list(loader, standard, root,
                                   node->as.method_decl.type_args, changed) &&
           scan_std_reference_list(loader, standard, root,
                                   node->as.method_decl.methods, changed);
  case AST_INTERFACE_DECL:
    return scan_std_reference_list(loader, standard, root,
                                   node->as.interface_decl.methods, changed);
  case AST_TYPE_DECL:
    return scan_std_reference_list(loader, standard, root,
                                   node->as.type_decl.fields, changed);
  case AST_VARIANT_DECL:
    return scan_std_reference_list(loader, standard, root,
                                   node->as.variant_decl.arms, changed);
  case AST_VARIANT_ARM:
    return scan_std_reference_list(loader, standard, root,
                                   node->as.variant_arm.fields, changed);
  case AST_FIELD_DECL:
    return scan_std_references(loader, standard, root,
                               node->as.field_decl.type, changed) &&
           scan_std_references(loader, standard, root,
                               node->as.field_decl.default_val, changed);
  case AST_EXTERN_DECL:
    return scan_std_reference_list(loader, standard, root,
                                   node->as.extern_decl.params, changed) &&
           scan_std_references(loader, standard, root,
                               node->as.extern_decl.ret_type, changed) &&
           scan_std_references(loader, standard, root,
                               node->as.extern_decl.var_type, changed);
  case AST_PARAM:
    return scan_std_references(loader, standard, root, node->as.param.type,
                               changed);
  case AST_VAR_DECL:
    return scan_std_references(loader, standard, root, node->as.var_decl.type,
                               changed) &&
           scan_std_references(loader, standard, root, node->as.var_decl.init,
                               changed);
  case AST_BLOCK:
    return scan_std_reference_list(loader, standard, root,
                                   node->as.block.statements, changed);
  case AST_RETURN_STMT:
    return scan_std_references(loader, standard, root,
                               node->as.return_stmt.value, changed);
  case AST_DEFER_STMT:
    return scan_std_references(loader, standard, root,
                               node->as.defer_stmt.expression, changed);
  case AST_IF_STMT:
    return scan_std_references(loader, standard, root,
                               node->as.if_stmt.condition, changed) &&
           scan_std_references(loader, standard, root,
                               node->as.if_stmt.then_branch, changed) &&
           scan_std_references(loader, standard, root,
                               node->as.if_stmt.else_branch, changed);
  case AST_WHILE_STMT:
    return scan_std_references(loader, standard, root,
                               node->as.while_stmt.condition, changed) &&
           scan_std_references(loader, standard, root,
                               node->as.while_stmt.body, changed);
  case AST_FOR_STMT:
    return scan_std_references(loader, standard, root,
                               node->as.for_stmt.iter, changed) &&
           scan_std_references(loader, standard, root,
                               node->as.for_stmt.body, changed);
  case AST_LOOP_STMT:
    return scan_std_references(loader, standard, root,
                               node->as.loop_stmt.body, changed);
  case AST_UNSAFE_BLOCK:
    return scan_std_references(loader, standard, root,
                               node->as.unsafe_block.body, changed);
  case AST_MATCH_STMT:
    return scan_std_references(loader, standard, root,
                               node->as.match_stmt.subject, changed) &&
           scan_std_reference_list(loader, standard, root,
                                   node->as.match_stmt.arms, changed);
  case AST_MATCH_ARM:
    return scan_std_references(loader, standard, root,
                               node->as.match_arm.pattern, changed) &&
           scan_std_references(loader, standard, root,
                               node->as.match_arm.guard, changed) &&
           scan_std_references(loader, standard, root,
                               node->as.match_arm.body, changed);
  case AST_BINARY_EXPR:
    return scan_std_references(loader, standard, root, node->as.binary.left,
                               changed) &&
           scan_std_references(loader, standard, root, node->as.binary.right,
                               changed);
  case AST_UNARY_EXPR:
    return scan_std_references(loader, standard, root, node->as.unary.expr,
                               changed);
  case AST_ASSIGN:
    return scan_std_references(loader, standard, root, node->as.assign.target,
                               changed) &&
           scan_std_references(loader, standard, root, node->as.assign.value,
                               changed);
  case AST_CALL_EXPR:
    return scan_std_references(loader, standard, root, node->as.call.callee,
                               changed) &&
           scan_std_reference_list(loader, standard, root,
                                   node->as.call.type_args, changed) &&
           scan_std_reference_list(loader, standard, root,
                                   node->as.call.args, changed);
  case AST_INDEX_EXPR:
    return scan_std_references(loader, standard, root, node->as.index.target,
                               changed) &&
           scan_std_references(loader, standard, root, node->as.index.index,
                               changed);
  case AST_FIELD_EXPR:
    return scan_std_field_reference(loader, standard, root, node, changed) &&
           scan_std_references(loader, standard, root, node->as.field.target,
                               changed);
  case AST_RANGE_EXPR:
    return scan_std_references(loader, standard, root,
                               node->as.range_expr.start, changed) &&
           scan_std_references(loader, standard, root,
                               node->as.range_expr.end, changed);
  case AST_CAST_EXPR:
    return scan_std_references(loader, standard, root, node->as.cast.expr,
                               changed) &&
           scan_std_references(loader, standard, root,
                               node->as.cast.target_type, changed);
  case AST_PROMOTE_EXPR:
    return scan_std_references(loader, standard, root,
                               node->as.promote.expr, changed);
  case AST_TRY_EXPR:
    return scan_std_references(loader, standard, root,
                               node->as.try_expr.expr, changed);
  case AST_CATCH_EXPR:
    return scan_std_references(loader, standard, root,
                               node->as.catch_expr.expr, changed) &&
           scan_std_references(loader, standard, root,
                               node->as.catch_expr.handler, changed);
  case AST_ARRAY_LITERAL:
    return scan_std_reference_list(loader, standard, root,
                                   node->as.array_literal.elems, changed);
  case AST_TUPLE_EXPR:
    return scan_std_reference_list(loader, standard, root,
                                   node->as.tuple_expr.elems, changed);
  case AST_NAMED_ARG:
    return scan_std_references(loader, standard, root,
                               node->as.named_arg.value, changed);
  case AST_TUPLE_DESTRUCTURE:
    return scan_std_reference_list(loader, standard, root,
                                   node->as.tuple_destructure.targets,
                                   changed) &&
           scan_std_references(loader, standard, root,
                               node->as.tuple_destructure.init, changed);
  case AST_TYPE_EXPR:
    if (node->as.type_expr.module &&
        strncmp(node->as.type_expr.module, "std.", 4) == 0) {
      const char *child = node->as.type_expr.module + 4;
      size_t length = strcspn(child, ".");
      char name[256];
      if (length && length < sizeof(name)) {
        memcpy(name, child, length);
        name[length] = '\0';
        if (!materialize_std_child(loader, standard, root, name, changed))
          return false;
      }
    }
    return scan_std_references(loader, standard, root,
                               node->as.type_expr.inner, changed) &&
           scan_std_reference_list(loader, standard, root,
                                   node->as.type_expr.elems, changed) &&
           scan_std_reference_list(loader, standard, root,
                                   node->as.type_expr.type_args, changed);
  default:
    return true;
  }
}

static bool materialize_standard_references(SourceLoader *loader,
                                            AstNode *program,
                                            AstNode *standard,
                                            const char *root) {
  bool changed;
  do {
    changed = false;
    if (!scan_std_references(loader, standard, root, program, &changed))
      return false;
  } while (changed);
  return true;
}

static FILE *temporary_ir(void) {
#ifdef _WIN32
  /* The Windows CRT's tmpfile uses the drive root, which can be read-only.
   * Reserve the name exclusively and delete it when the last handle closes. */
  char *name = _tempnam(getenv("TEMP"), "vyr");
  if (!name)
    return NULL;
  int fd = _open(name, _O_CREAT | _O_EXCL | _O_RDWR | _O_BINARY |
                           _O_TEMPORARY | _O_NOINHERIT,
                 _S_IREAD | _S_IWRITE);
  free(name);
  if (fd < 0)
    return NULL;
  FILE *file = _fdopen(fd, "w+b");
  if (!file)
    _close(fd);
  return file;
#else
  return tmpfile();
#endif
}

/* Some unsupported constructs are detected during lowering. Stage the IR
 * before opening the destination so a refusal preserves the last good IR. */
static bool emit_ir_file(const char *path, AstNode *program, TypeContext *types,
                         const RunesTarget *target) {
  FILE *staged = temporary_ir();
  if (!staged) {
    perror("temporary LLVM IR");
    return false;
  }
  if (!native_emit_ir(staged, program, types, target) ||
      fflush(staged) != 0 || fseek(staged, 0, SEEK_SET) != 0) {
    if (ferror(staged))
      perror("temporary LLVM IR");
    fclose(staged);
    return false;
  }
  FILE *out = fopen(path, "wb");
  if (!out) {
    perror(path);
    fclose(staged);
    return false;
  }
  char buffer[16384];
  size_t n;
  bool ok = true;
  while ((n = fread(buffer, 1, sizeof(buffer), staged)) > 0) {
    if (fwrite(buffer, 1, n, out) != n) {
      ok = false;
      break;
    }
  }
  if (ferror(staged))
    ok = false;
  if (fclose(staged) != 0)
    ok = false;
  if (fclose(out) != 0)
    ok = false;
  if (!ok)
    fprintf(stderr, "Could not write LLVM IR to %s\n", path);
  return ok;
}

int main(int argc, char **argv) {
  if (argc == 2 && strcmp(argv[1], "--host-info") == 0) {
    const char *host = runes_target_host_triple();
    if (!host) {
      fprintf(stderr, "Cannot infer a supported host target\n");
      return 1;
    }
    puts(host);
    return 0;
  }
  Config config = parse_args(argc, argv);
  bool had_error = false;
  RunesProject project;
  runes_project_init(&project);
  bool has_project = false;
  RunesTarget target;
  char *discovered_manifest = NULL;
  char *stdlib_root = NULL;
  char **module_paths = NULL;
  size_t module_path_count = 0;

  if (config.project_filename)
    discovered_manifest = strdup(config.project_filename);
  else
    discovered_manifest = runes_project_discover(".");
  if (discovered_manifest) {
    if (!runes_project_load(&project, discovered_manifest)) {
      had_error = true;
      goto early_cleanup;
    }
    has_project = true;
  }
  const char *target_name =
      config.target_name
          ? config.target_name
          : project.target ? project.target : runes_target_host_triple();
  if (!target_name) {
    fprintf(stderr,
            "Cannot infer a supported host target; pass --target explicitly\n");
    had_error = true;
    goto early_cleanup;
  }
  if (!runes_target_parse(target_name, &target)) {
    fprintf(stderr, "Unsupported target triple: %s\n", target_name);
    had_error = true;
    goto early_cleanup;
  }
  if (config.target_info) {
    printf("%s\n", target.triple);
    goto early_cleanup;
  }
  if (config.file_count == 0 && !config.project_info) {
    if (!has_project) {
      fprintf(stderr, "No input file and no vyrun.toml or runes.toml project found\n");
      print_usage(argv[0]);
      had_error = true;
      goto early_cleanup;
    }
    config.filenames[config.file_count++] = project.entry;
  }
  if (has_project && !config.no_prelude)
    config.with_prelude = true;

  stdlib_root = discover_stdlib(&config, argv[0]);
  if ((config.stdlib_path || getenv("RUNES_STDLIB") || config.with_prelude) &&
      !stdlib_root) {
    had_error = true;
    goto early_cleanup;
  }

  size_t maximum_paths =
      project.module_root_count + (size_t)config.module_path_count + 1;
  const char *environment_paths = getenv("RUNES_PATH");
  if (environment_paths)
    for (const char *p = environment_paths; *p; p++)
      if (*p == RUNES_PATH_DELIMITER[0])
        maximum_paths++;
  if (environment_paths && *environment_paths)
    maximum_paths++;
  module_paths = calloc(maximum_paths ? maximum_paths : 1, sizeof(char *));
  if (!module_paths) {
    fprintf(stderr, "Out of memory while configuring module paths\n");
    had_error = true;
    goto early_cleanup;
  }
  for (size_t i = 0; i < project.module_root_count; i++) {
    if (!append_unique_module_path(module_paths, &module_path_count,
                                   strdup(project.module_roots[i]))) {
      fprintf(stderr, "Out of memory while configuring module paths\n");
      had_error = true;
      goto early_cleanup;
    }
  }
  for (int i = 0; i < config.module_path_count; i++) {
    char *canonical = runes_host_realpath(config.module_paths[i]);
    if (!canonical) {
      perror(config.module_paths[i]);
      had_error = true;
      goto early_cleanup;
    }
    append_unique_module_path(module_paths, &module_path_count, canonical);
  }
  if (environment_paths && *environment_paths) {
    char *copy = strdup(environment_paths);
    char *state = NULL;
    if (!copy) {
      had_error = true;
      goto early_cleanup;
    }
    for (char *part = strtok_r(copy, RUNES_PATH_DELIMITER, &state); part;
         part = strtok_r(NULL, RUNES_PATH_DELIMITER, &state)) {
      char *canonical = runes_host_realpath(part);
      if (!canonical) {
        perror(part);
        free(copy);
        had_error = true;
        goto early_cleanup;
      }
      append_unique_module_path(module_paths, &module_path_count, canonical);
    }
    free(copy);
  }

  if (config.project_info) {
    if (!has_project) {
      fprintf(stderr, "No vyrun.toml or runes.toml project found\n");
      had_error = true;
      goto early_cleanup;
    }
    printf("manifest: %s\n", project.manifest_path);
    printf("project: %s\n", project.name);
    printf("entry: %s\n", project.entry);
    printf("target: %s\n", target.triple);
    printf("stdlib: %s\n", stdlib_root ? stdlib_root : "<not found>");
    printf("prelude: %s\n", config.with_prelude ? "enabled" : "disabled");
    for (size_t i = 0; i < module_path_count; i++)
      printf("module-root: %s\n", module_paths[i]);
    for (size_t i = 0; i < project.dependency_count; i++)
      printf("dependency: %s = %s\n", project.dependency_names[i],
             project.dependency_paths[i]);
    goto early_cleanup;
  }

  Arena arena;
  if (!arena_init(&arena)) {
    fprintf(stderr, "Out of memory while initializing compiler arena\n");
    had_error = true;
    goto early_cleanup;
  }

  StrTab strtab;
  strtab_init(&strtab, &arena);

  AstNode *program = NULL;
  AstNode **next_decl = NULL;
  AstNode *standard_module = NULL;
  SourceLoader loader = {.arena = &arena,
                         .strtab = &strtab,
                         .module_paths = (const char **)module_paths,
                         .module_path_count = module_path_count,
                         .target = &target};

  if (config.lex_only) {
    for (int i = 0; i < config.file_count; i++) {
      char *canonical = runes_host_realpath(config.filenames[i]);
      if (!canonical) {
        perror(config.filenames[i]);
        had_error = true;
        goto cleanup;
      }
      char *source = read_source_file(canonical, &had_error);
      if (!source) {
        free(canonical);
        goto cleanup;
      }
      Lexer lexer;
      lexer_init(&lexer, source, &strtab);
      Token token;
      do {
        token = lexer_next_token(&lexer);
        printf("[%s] %s at %d:%d: '%.*s'\n", canonical,
               token_kind_to_string(token.kind), token.line, token.column,
               (int)token.length, token.start);
      } while (token.kind != TOKEN_EOF);
      free(source);
      free(canonical);
    }
    goto cleanup;
  }

  if (config.with_prelude) {
    char *prelude = NULL;
    if (!find_source(&loader, "prelude", stdlib_root, "prelude", &prelude)) {
      free(prelude);
      goto cleanup;
    }
    char *canonical = prelude ? runes_host_realpath(prelude) : NULL;
    free(prelude);
    if (!canonical) {
      fprintf(stderr, "Standard library has no prelude.vyr or prelude.runes: %s\n",
              stdlib_root);
      had_error = true;
      goto cleanup;
    }
    AstNode *prelude_program =
        load_source_program(&loader, canonical, stdlib_root);
    free(canonical);
    if (!prelude_program ||
        !append_program_declarations(&program, &next_decl, prelude_program)) {
      had_error = true;
      goto cleanup;
    }
  }

  bool inject_std_namespace = stdlib_root != NULL;
  if (inject_std_namespace) {
    char *standard_manifest = NULL;
    if (!find_source(&loader, "std", stdlib_root, "mod", &standard_manifest)) {
      free(standard_manifest);
      goto cleanup;
    }
    char *canonical_standard =
        standard_manifest ? runes_host_realpath(standard_manifest) : NULL;
    free(standard_manifest);
    for (int i = 0; canonical_standard && i < config.file_count; i++) {
      char *canonical_input = runes_host_realpath(config.filenames[i]);
      if (canonical_input && strcmp(canonical_input, canonical_standard) == 0)
        inject_std_namespace = false;
      free(canonical_input);
    }
    free(canonical_standard);
  }

  /*
   * Load the standard namespace before explicit inputs. A source file beneath
   * the stdlib root may also be named directly on the command line while
   * developing the library. Loading the input first and then reusing its AST
   * inside `std` would let append_program_declarations splice the same linked
   * declaration list into two parents, creating a cycle.
   */
  if (inject_std_namespace) {
    AstNode *standard =
        load_named_root_module(&loader, &arena, "std", stdlib_root, true);
    standard_module =
        standard ? standard->as.program.declarations : NULL;
    if (!standard ||
        !append_program_declarations(&program, &next_decl, standard)) {
      had_error = true;
      goto cleanup;
    }
  }

  for (int i = 0; i < config.file_count; i++) {
    char *canonical = runes_host_realpath(config.filenames[i]);
    if (!canonical) {
      perror(config.filenames[i]);
      had_error = true;
      goto cleanup;
    }
    if (source_loader_index(&loader, canonical) >= 0) {
      if (inject_std_namespace &&
          path_is_within_directory(canonical, stdlib_root)) {
        /*
         * The file is already reachable through the std root. Analyze that
         * single AST instance in its module context; do not append its
         * declarations again at the program root.
         */
        free(canonical);
        continue;
      }
      fprintf(stderr, "Source file loaded more than once: %s\n", canonical);
      free(canonical);
      had_error = true;
      goto cleanup;
    }
    char *base = runes_host_path_directory(canonical);
    if (!base) {
      fprintf(stderr, "Out of memory while resolving source path %s\n",
              canonical);
      free(canonical);
      had_error = true;
      goto cleanup;
    }
    AstNode *file_program = load_source_program(&loader, canonical, base);
    free(base);
    free(canonical);
    if (!file_program) {
      had_error = true;
      goto cleanup;
    }

    if (!append_program_declarations(&program, &next_decl, file_program)) {
      had_error = true;
      goto cleanup;
    }
  }

  for (size_t i = 0; i < project.dependency_count; i++) {
    AstNode *dependency =
        load_named_root_module(&loader, &arena, project.dependency_names[i],
                               project.dependency_paths[i], false);
    if (!dependency ||
        !append_program_declarations(&program, &next_decl, dependency)) {
      had_error = true;
      goto cleanup;
    }
  }

  if (standard_module &&
      !materialize_standard_references(&loader, program, standard_module,
                                       stdlib_root)) {
    had_error = true;
    goto cleanup;
  }

  if (config.dump_ast && program) {
    ast_print(program);
  }

  if (config.parse_only)
    goto cleanup;

  if (!monomorphize_program(&arena, program)) {
    had_error = true;
    goto cleanup;
  }

  // Phase 2: Name Resolution
  SymbolTable st;
  symbol_table_init(&st, &arena);

  Resolver resolver;
  resolver_init(&resolver, &st);
  resolver_resolve(&resolver, program);

  if (resolver.had_error) {
    fprintf(stderr, "Name resolution failed with %d error(s)\n",
            resolver.error_count);
    had_error = true;
    goto cleanup;
  }

  // Phase 3: Type Checking
  TypeContext tctx;
  type_context_init(&tctx, &arena);

  TypeChecker tc;
  typechecker_init(&tc, &arena, &tctx, &st);
  typechecker_check(&tc, program);

  if (tc.had_error) {
    fprintf(stderr, "Type checking failed with %d error(s)\n", tc.error_count);
    had_error = true;
    goto cleanup;
  }

  reachability_mark(program);

  if (config.emit_ir_filename &&
      !emit_ir_file(config.emit_ir_filename, program, &tctx, &target)) {
    had_error = true;
    goto cleanup;
  }

  if (config.emit_c_filename) {
    FILE *out = fopen(config.emit_c_filename, "wb");
    if (!out) {
      perror("fopen");
      had_error = true;
      goto cleanup;
    }

    Codegen cg;
    codegen_init(&cg, out, &arena, target.hosted);
    bool ok = codegen_emit_c(&cg, program);
    fclose(out);
    if (!ok) {
      fprintf(stderr, "Code generation failed with %d error(s)\n",
              cg.error_count);
      had_error = true;
      goto cleanup;
    }
  }

cleanup:
  if (loader.had_error)
    had_error = true;
  arena_destroy(&arena);
  for (size_t i = 0; i < loader.file_count; i++) {
    free(loader.sources[i]);
    free(loader.paths[i]);
  }
  free(loader.sources);
  free(loader.paths);
  free(loader.programs);
  free(loader.loading);

early_cleanup:
  for (size_t i = 0; i < module_path_count; i++)
    free(module_paths[i]);
  free(module_paths);
  free(stdlib_root);
  free(discovered_manifest);
  runes_project_destroy(&project);
  free(config.filenames);
  free(config.module_paths);

  return had_error ? 1 : 0;
}
