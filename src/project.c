#define _XOPEN_SOURCE 700

#include "host.h"
#include "project.h"
#include <ctype.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#elif defined(__APPLE__)
#include <mach-o/dyld.h>
#endif

char *runes_host_realpath(const char *path) {
#ifdef _WIN32
  /* _fullpath alone also succeeds for missing files and does not resolve
   * junctions. Use the final path so aliases share the loader's module key. */
  HANDLE handle = CreateFileA(path, 0,
                              FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                              NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
  if (handle == INVALID_HANDLE_VALUE) {
    errno = GetLastError() == ERROR_ACCESS_DENIED ? EACCES : ENOENT;
    return NULL;
  }
  DWORD size = GetFinalPathNameByHandleA(handle, NULL, 0, 0);
  char *result = size ? malloc(size) : NULL;
  DWORD n = result ? GetFinalPathNameByHandleA(handle, result, size, 0) : 0;
  CloseHandle(handle);
  if (!n || n >= size) {
    errno = size && !result ? ENOMEM : EIO;
    free(result);
    return NULL;
  }
  /* Translate Win32 extended paths into the CRT spelling used by fopen. */
  if (strncmp(result, "\\\\?\\UNC\\", 8) == 0) {
    memmove(result + 2, result + 8, n - 8 + 1);
  } else if (strncmp(result, "\\\\?\\", 4) == 0) {
    memmove(result, result + 4, n - 4 + 1);
  }
  for (char *s = result; *s; s++)
    if (*s == '\\')
      *s = '/';
  return result;
#else
  return realpath(path, NULL);
#endif
}

char *runes_host_executable_path(const char *argv0) {
  /* A program launched through PATH can have a bare argv[0]. */
#if defined(_WIN32)
  char *program = NULL;
  if (_get_pgmptr(&program) == 0 && program)
    return runes_host_realpath(program);
#elif defined(__APPLE__)
  uint32_t size = 0;
  _NSGetExecutablePath(NULL, &size);
  char *buffer = size ? malloc(size) : NULL;
  if (buffer) {
    char *result = _NSGetExecutablePath(buffer, &size) == 0
                       ? runes_host_realpath(buffer)
                       : NULL;
    free(buffer);
    if (result)
      return result;
  }
#elif defined(__linux__)
  char *result = runes_host_realpath("/proc/self/exe");
  if (result)
    return result;
#endif
  return runes_host_realpath(argv0);
}

static char *duplicate_range(const char *start, size_t length) {
  char *result = malloc(length + 1);
  if (!result)
    return NULL;
  memcpy(result, start, length);
  result[length] = '\0';
  return result;
}

char *runes_host_path_directory(const char *path) {
  const char *slash = strrchr(path, '/');
  if (!slash)
    return strdup(".");
  if (slash == path)
    return strdup("/");
#ifdef _WIN32
  /* C:/ and //server/share are roots. Walking to their parent stays put. */
  if (path[1] == ':' && slash == path + 2)
    return duplicate_range(path, 3);
  if (path[0] == '/' && path[1] == '/' && strchr(path + 2, '/') == slash)
    return strdup(path);
#endif
  return duplicate_range(path, (size_t)(slash - path));
}

static char *path_join(const char *left, const char *right) {
  size_t left_length = strlen(left);
  size_t right_length = strlen(right);
  bool separator = left_length && left[left_length - 1] != '/';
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

static char *trim(char *text) {
  while (isspace((unsigned char)*text))
    text++;
  char *end = text + strlen(text);
  while (end > text && isspace((unsigned char)end[-1]))
    end--;
  *end = '\0';
  return text;
}

static void manifest_error(const char *path, size_t line, const char *message) {
  fprintf(stderr, "%s:%zu: manifest error: %s\n", path, line, message);
}

static char *parse_quoted_string(const char *value) {
  while (isspace((unsigned char)*value))
    value++;
  if (*value != '"')
    return NULL;
  value++;
  const char *end = strchr(value, '"');
  if (!end)
    return NULL;
  for (const char *tail = end + 1; *tail; tail++)
    if (!isspace((unsigned char)*tail))
      return NULL;
  return duplicate_range(value, (size_t)(end - value));
}

static bool append_string(char ***items, size_t *count, char *value) {
  char **grown = realloc(*items, sizeof(char *) * (*count + 1));
  if (!grown)
    return false;
  grown[*count] = value;
  *items = grown;
  (*count)++;
  return true;
}

static bool append_dependency(RunesProject *project, char *name, char *path) {
  size_t count = project->dependency_count;
  char **names =
      realloc(project->dependency_names, sizeof(char *) * (count + 1));
  if (!names)
    return false;
  project->dependency_names = names;
  char **paths =
      realloc(project->dependency_paths, sizeof(char *) * (count + 1));
  if (!paths)
    return false;
  project->dependency_paths = paths;
  project->dependency_names[count] = name;
  project->dependency_paths[count] = path;
  project->dependency_count++;
  return true;
}

static bool is_module_name(const char *name) {
  if (!name || !(isalpha((unsigned char)name[0]) || name[0] == '_'))
    return false;
  for (size_t i = 1; name[i]; i++)
    if (!(isalnum((unsigned char)name[i]) || name[i] == '_'))
      return false;
  return true;
}

static char *canonical_project_path(const RunesProject *project,
                                    const char *relative) {
  char *joined = path_join(project->root, relative);
  if (!joined)
    return NULL;
  char *canonical = runes_host_realpath(joined);
  if (!canonical)
    fprintf(stderr, "%s: %s\n", joined, strerror(errno));
  free(joined);
  return canonical;
}

static bool parse_string_array(RunesProject *project, const char *value,
                               size_t line) {
  while (isspace((unsigned char)*value))
    value++;
  if (*value++ != '[') {
    manifest_error(project->manifest_path, line,
                   "module roots must be an array of strings");
    return false;
  }
  for (;;) {
    while (isspace((unsigned char)*value))
      value++;
    if (*value == ']') {
      value++;
      while (isspace((unsigned char)*value))
        value++;
      if (*value) {
        manifest_error(project->manifest_path, line,
                       "unexpected text after module roots");
        return false;
      }
      return true;
    }
    if (*value != '"') {
      manifest_error(project->manifest_path, line,
                     "module roots must contain quoted strings");
      return false;
    }
    value++;
    const char *end = strchr(value, '"');
    if (!end) {
      manifest_error(project->manifest_path, line,
                     "unterminated module root string");
      return false;
    }
    char *relative = duplicate_range(value, (size_t)(end - value));
    char *canonical =
        relative ? canonical_project_path(project, relative) : NULL;
    free(relative);
    if (!canonical || !append_string(&project->module_roots,
                                     &project->module_root_count, canonical)) {
      free(canonical);
      return false;
    }
    value = end + 1;
    while (isspace((unsigned char)*value))
      value++;
    if (*value == ',') {
      value++;
      continue;
    }
    if (*value != ']') {
      manifest_error(project->manifest_path, line,
                     "expected ',' or ']' in module roots");
      return false;
    }
  }
}

static char *parse_dependency_path(const char *value) {
  while (isspace((unsigned char)*value))
    value++;
  if (*value == '"')
    return parse_quoted_string(value);
  if (*value++ != '{')
    return NULL;
  while (isspace((unsigned char)*value))
    value++;
  if (strncmp(value, "path", 4) != 0)
    return NULL;
  value += 4;
  while (isspace((unsigned char)*value))
    value++;
  if (*value++ != '=')
    return NULL;
  while (isspace((unsigned char)*value))
    value++;
  if (*value++ != '"')
    return NULL;
  const char *end = strchr(value, '"');
  if (!end)
    return NULL;
  char *result = duplicate_range(value, (size_t)(end - value));
  value = end + 1;
  while (isspace((unsigned char)*value))
    value++;
  if (*value != '}') {
    free(result);
    return NULL;
  }
  value++;
  while (isspace((unsigned char)*value))
    value++;
  if (*value) {
    free(result);
    return NULL;
  }
  return result;
}

void runes_project_init(RunesProject *project) {
  memset(project, 0, sizeof(*project));
}

void runes_project_destroy(RunesProject *project) {
  free(project->manifest_path);
  free(project->root);
  free(project->name);
  free(project->entry);
  free(project->target);
  for (size_t i = 0; i < project->module_root_count; i++)
    free(project->module_roots[i]);
  free(project->module_roots);
  for (size_t i = 0; i < project->dependency_count; i++) {
    free(project->dependency_names[i]);
    free(project->dependency_paths[i]);
  }
  free(project->dependency_names);
  free(project->dependency_paths);
  memset(project, 0, sizeof(*project));
}

char *runes_project_discover(const char *start_directory) {
  char *current = runes_host_realpath(start_directory ? start_directory : ".");
  if (!current)
    return NULL;
  for (;;) {
    /* Prefer the new name only within the same directory. A nested
     * legacy project still takes precedence over an ancestor project. */
    static const char *const names[] = {"vyrun.toml", "runes.toml"};
    for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
      char *candidate = path_join(current, names[i]);
      if (!candidate) {
        free(current);
        return NULL;
      }
      if (regular_file_exists(candidate)) {
        free(current);
        return candidate;
      }
      free(candidate);
    }
    char *parent = runes_host_path_directory(current);
    if (parent && strcmp(current, parent) == 0) {
      free(parent);
      break;
    }
    free(current);
    current = parent;
    if (!current)
      return NULL;
  }
  free(current);
  return NULL;
}

/* C11 replacement for getline, including the final unterminated line.
 * Returns 1 for a line, 0 for EOF and -1 for read/allocation failure. */
static int read_manifest_line(FILE *file, char **buffer, size_t *capacity) {
  size_t n = 0;
  for (;;) {
    int ch = fgetc(file);
    if (ch == EOF) {
      if (ferror(file))
        return -1;
      if (!n)
        return 0;
      break;
    }
    if (n + 1 >= *capacity) {
      if (*capacity > SIZE_MAX / 2)
        return -1;
      size_t next = *capacity ? *capacity * 2 : 256;
      char *grown = realloc(*buffer, next);
      if (!grown)
        return -1;
      *buffer = grown;
      *capacity = next;
    }
    (*buffer)[n++] = (char)ch;
    if (ch == '\n')
      break;
  }
  (*buffer)[n] = '\0';
  return 1;
}

bool runes_project_load(RunesProject *project, const char *manifest_path) {
  char *canonical = runes_host_realpath(manifest_path);
  if (!canonical) {
    fprintf(stderr, "%s: %s\n", manifest_path, strerror(errno));
    return false;
  }
  FILE *file = fopen(canonical, "r");
  if (!file) {
    fprintf(stderr, "%s: %s\n", canonical, strerror(errno));
    free(canonical);
    return false;
  }
  project->manifest_path = canonical;
  project->root = runes_host_path_directory(canonical);
  if (!project->root) {
    fclose(file);
    return false;
  }

  enum {
    SECTION_NONE,
    SECTION_PROJECT,
    SECTION_MODULES,
    SECTION_DEPENDENCIES
  } section = SECTION_NONE;
  char *line_text = NULL;
  size_t capacity = 0, line = 0;
  bool ok = true;
  while (ok) {
    int status = read_manifest_line(file, &line_text, &capacity);
    if (status < 0) {
      manifest_error(canonical, line + 1, "could not read manifest");
      ok = false;
    }
    if (status <= 0)
      break;
    line++;
    char *comment = strchr(line_text, '#');
    if (comment)
      *comment = '\0';
    char *text = trim(line_text);
    if (!*text)
      continue;
    if (*text == '[') {
      if (strcmp(text, "[project]") == 0)
        section = SECTION_PROJECT;
      else if (strcmp(text, "[modules]") == 0)
        section = SECTION_MODULES;
      else if (strcmp(text, "[dependencies]") == 0)
        section = SECTION_DEPENDENCIES;
      else {
        manifest_error(canonical, line, "unknown section");
        ok = false;
      }
      continue;
    }
    char *equals = strchr(text, '=');
    if (!equals) {
      manifest_error(canonical, line, "expected key = value");
      ok = false;
      continue;
    }
    *equals = '\0';
    char *key = trim(text);
    char *value = trim(equals + 1);
    if (section == SECTION_PROJECT &&
        (strcmp(key, "name") == 0 || strcmp(key, "entry") == 0 ||
         strcmp(key, "target") == 0)) {
      char *parsed = parse_quoted_string(value);
      char **field = strcmp(key, "name") == 0
                         ? &project->name
                         : strcmp(key, "entry") == 0 ? &project->entry
                                                     : &project->target;
      if (!parsed || *field) {
        free(parsed);
        manifest_error(canonical, line, "invalid or duplicate project field");
        ok = false;
      } else {
        *field = parsed;
      }
    } else if (section == SECTION_MODULES && strcmp(key, "roots") == 0) {
      if (project->module_root_count ||
          !parse_string_array(project, value, line))
        ok = false;
    } else if (section == SECTION_DEPENDENCIES) {
      char *relative = parse_dependency_path(value);
      char *path = relative ? canonical_project_path(project, relative) : NULL;
      char *name = strdup(key);
      free(relative);
      bool duplicate = false;
      for (size_t i = 0; i < project->dependency_count; i++)
        if (strcmp(project->dependency_names[i], key) == 0 ||
            (path && strcmp(project->dependency_paths[i], path) == 0))
          duplicate = true;
      if (!path || !name || !is_module_name(name) || strcmp(name, "std") == 0 ||
          duplicate || !append_dependency(project, name, path)) {
        free(path);
        free(name);
        manifest_error(canonical, line, "invalid path dependency");
        ok = false;
      }
    } else {
      manifest_error(canonical, line, "unknown field");
      ok = false;
    }
  }
  free(line_text);
  fclose(file);
  if (!ok)
    return false;
  if (!project->name || !project->entry) {
    manifest_error(canonical, line ? line : 1,
                   "[project] requires name and entry");
    return false;
  }
  char *entry = canonical_project_path(project, project->entry);
  if (!entry)
    return false;
  free(project->entry);
  project->entry = entry;
  if (!project->module_root_count) {
    char *default_root = path_join(project->root, "src");
    char *canonical_root = default_root ? runes_host_realpath(default_root) : NULL;
    free(default_root);
    if (!canonical_root ||
        !append_string(&project->module_roots, &project->module_root_count,
                       canonical_root)) {
      free(canonical_root);
      fprintf(stderr, "%s: default module root 'src' does not exist\n",
              project->manifest_path);
      return false;
    }
  }
  return true;
}
