#include "../target.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

typedef struct {
  const char *canonical;
  const char *llvm;
  const char *arch;
  const char *os;
  const char *env;
  bool hosted;
  const char *aliases[8];
} TargetCase;

static const TargetCase cases[] = {
    {"x86_64-unknown-linux-gnu", "x86_64-unknown-linux-gnu",
     "x86_64", "linux", "gnu", true,
     {"linux-x64", "x86_64-linux", "amd64-linux-gnu", "x86_64-pc-linux-gnu"}},
    {"aarch64-unknown-linux-gnu", "aarch64-unknown-linux-gnu",
     "aarch64", "linux", "gnu", true,
     {"linux-arm64", "aarch64-linux-gnu", "arm64-unknown-linux-gnu"}},
    {"x86_64-apple-darwin", "x86_64-apple-darwin",
     "x86_64", "macos", "none", true,
     {"macos-x64", "x86_64-macos", "darwin-amd64"}},
    {"aarch64-apple-darwin", "arm64-apple-darwin",
     "aarch64", "macos", "none", true,
     {"macos-arm64", "arm64-apple-darwin", "arm64-macos", "aarch64-darwin"}},
    {"x86_64-w64-windows-gnu", "x86_64-w64-windows-gnu",
     "x86_64", "windows", "gnu", true,
     {"windows-x64", "win32-x64", "x86_64-win32", "amd64-pc-windows-gnu",
      "x86_64-w64-mingw32", "x86_64-windows-gnu"}},
    {"aarch64-w64-windows-gnu", "aarch64-w64-windows-gnu",
     "aarch64", "windows", "gnu", true,
     {"windows-arm64", "win32-arm64", "aarch64-windows", "arm64-w64-windows-gnu",
      "aarch64-w64-mingw32", "arm64-win32-gnu"}},
    {"x86_64-unknown-linux-none", "x86_64-unknown-linux-none",
     "x86_64", "linux", "none", false, {"x86_64-linux-none"}},
    {"x86_64-unknown-runes-none", "x86_64-unknown-none-elf",
     "x86_64", "runes", "none", false, {"x86_64-runes-none"}},
};

static void check_case(const TargetCase *expected, const char *input) {
  RunesTarget target;
  assert(runes_target_parse(input, &target));
  assert(!strcmp(target.triple, expected->canonical));
  assert(!strcmp(runes_target_llvm_triple(&target), expected->llvm));
  assert(!strcmp(runes_target_arch_name(&target), expected->arch));
  assert(!strcmp(runes_target_os_name(&target), expected->os));
  assert(!strcmp(runes_target_env_name(&target), expected->env));
  assert(target.hosted == expected->hosted);
  assert(target.little_endian && target.pointer_width == 64);
}

int main(void) {
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
    check_case(&cases[i], cases[i].canonical);
    for (size_t j = 0; cases[i].aliases[j]; ++j)
      check_case(&cases[i], cases[i].aliases[j]);
  }

  RunesTarget target = {0};
  const char *invalid[] = {
      NULL, "", "-", "linux", "arm64", "linux-", "-x64", "linux-x86",
      "i686-w64-mingw32", "x86_64-pc-windows-msvc", "x86_64-linux-musl",
      "arm64-unknown-runes-none", "arm64-unknown-linux-none", "macos-arm64-",
      "aarch64-apple-darwin-extra", "win32-arm64e", "not-linux-x64",
  };
  for (size_t i = 0; i < sizeof(invalid) / sizeof(invalid[0]); ++i) {
    assert(!runes_target_parse(invalid[i], &target));
    assert(target.triple == NULL);
  }
  assert(!runes_target_parse("linux-x64", NULL));
  assert(!runes_target_llvm_triple(NULL));

  const char *host = runes_target_host_triple();
  if (host) {
    assert(runes_target_parse(host, &target));
    assert(!strcmp(host, target.triple));
    assert(target.hosted);
  }
#if defined(__linux__) && defined(__x86_64__) && !defined(__ILP32__) && \
    !defined(__ANDROID__) && !defined(_WIN32) && !defined(__APPLE__)
  assert(host && !strcmp(host, "x86_64-unknown-linux-gnu"));
#endif
  puts("target tests passed");
  return 0;
}
