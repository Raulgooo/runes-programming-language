#ifndef RUNES_HOST_H
#define RUNES_HOST_H

/* Host paths describe the filesystem running the compiler, independently of
 * the target selected for the generated code. Canonical paths use '/'. */
#ifdef _WIN32
#define RUNES_PATH_DELIMITER ";"
#else
#define RUNES_PATH_DELIMITER ":"
#endif

char *runes_host_realpath(const char *path);
char *runes_host_executable_path(const char *argv0);
char *runes_host_path_directory(const char *path);

#endif
