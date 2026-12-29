#include "target.h"
#include <string.h>

typedef struct {
  RunesTargetOs os;
  RunesTargetEnv env;
  bool hosted;
  const char *triples[2]; /* Indexed by RunesTargetArch. */
  const char *aliases[10]; /* Alternate spellings after the architecture. */
} TargetProfile;

enum { LINUX_GNU, MACOS, WINDOWS_GNU, LINUX_NONE, RUNES_NONE };

static const TargetProfile profiles[] = {
    [LINUX_GNU] = {RUNES_OS_LINUX, RUNES_ENV_GNU, true,
                   {"x86_64-unknown-linux-gnu", "aarch64-unknown-linux-gnu"},
                   {"linux", "linux-gnu", "unknown-linux", "pc-linux-gnu"}},
    [MACOS] = {RUNES_OS_MACOS, RUNES_ENV_NONE, true,
               {"x86_64-apple-darwin", "aarch64-apple-darwin"},
               {"macos", "darwin", "apple-macos", "apple-macosx"}},
    [WINDOWS_GNU] = {RUNES_OS_WINDOWS, RUNES_ENV_GNU, true,
                     {"x86_64-w64-windows-gnu", "aarch64-w64-windows-gnu"},
                     {"windows", "win32", "windows-gnu", "win32-gnu",
                      "pc-windows-gnu", "w64-mingw32", "w64-win32-gnu",
                      "unknown-windows-gnu", "mingw32"}},
    [LINUX_NONE] = {RUNES_OS_LINUX, RUNES_ENV_NONE, false,
                    {"x86_64-unknown-linux-none", NULL}, {"linux-none"}},
    [RUNES_NONE] = {RUNES_OS_RUNES, RUNES_ENV_NONE, false,
                    {"x86_64-unknown-runes-none", NULL}, {"runes-none"}},
};

const char *runes_target_host_triple(void) {
  RunesTargetArch arch;
#if defined(__ILP32__) || defined(__AARCH64EB__)
  return NULL;
#elif defined(__aarch64__) || defined(__arm64__) || defined(_M_ARM64)
  arch = RUNES_ARCH_AARCH64;
#elif defined(__x86_64__) || defined(__amd64__) || defined(_M_X64)
  arch = RUNES_ARCH_X86_64;
#else
  return NULL;
#endif

#if defined(_WIN32)
  return profiles[WINDOWS_GNU].triples[arch];
#elif defined(__APPLE__) && defined(__MACH__)
  return profiles[MACOS].triples[arch];
#elif defined(__linux__) && !defined(__ANDROID__)
  return profiles[LINUX_GNU].triples[arch];
#else
  (void)arch;
  return NULL;
#endif
}

static bool matches(const char *part, size_t length, const char *name) {
  return strlen(name) == length && memcmp(part, name, length) == 0;
}

static bool parse_arch(const char *part, size_t length, RunesTargetArch *arch) {
  if (matches(part, length, "x86_64") || matches(part, length, "amd64") ||
      matches(part, length, "x64"))
    *arch = RUNES_ARCH_X86_64;
  else if (matches(part, length, "aarch64") || matches(part, length, "arm64"))
    *arch = RUNES_ARCH_AARCH64;
  else
    return false;
  return true;
}

static bool matches_platform(const TargetProfile *profile, const char *name,
                             size_t length) {
  const char *canonical = strchr(profile->triples[RUNES_ARCH_X86_64], '-') + 1;
  if (matches(name, length, canonical))
    return true;
  size_t count = sizeof(profile->aliases) / sizeof(profile->aliases[0]);
  for (size_t i = 0; i < count && profile->aliases[i]; ++i)
    if (matches(name, length, profile->aliases[i]))
      return true;
  return false;
}

bool runes_target_parse(const char *triple, RunesTarget *target) {
  if (!triple || !target)
    return false;

  const char *sep = strchr(triple, '-');
  if (!sep)
    return false;

  /* Accept both compiler triples and short OS-arch names like macos-arm64. */
  RunesTargetArch arch;
  const char *platform;
  size_t length;
  if (parse_arch(triple, (size_t)(sep - triple), &arch)) {
    platform = sep + 1;
    length = strlen(platform);
  } else if (parse_arch(sep + 1, strlen(sep + 1), &arch)) {
    platform = triple;
    length = (size_t)(sep - triple);
  } else {
    return false;
  }

  for (size_t i = 0; i < sizeof(profiles) / sizeof(profiles[0]); ++i) {
    const TargetProfile *profile = &profiles[i];
    if (!profile->triples[arch] || !matches_platform(profile, platform, length))
      continue;
    *target = (RunesTarget){.triple = profile->triples[arch],
                            .arch = arch,
                            .os = profile->os,
                            .env = profile->env,
                            .pointer_width = 64,
                            .little_endian = true,
                            .hosted = profile->hosted};
    return true;
  }
  return false;
}

const char *runes_target_llvm_triple(const RunesTarget *target) {
  if (!target)
    return NULL;
  /* The Runes kernel profile has no corresponding LLVM OS. */
  if (target->os == RUNES_OS_RUNES)
    return "x86_64-unknown-none-elf";
  if (target->os == RUNES_OS_MACOS && target->arch == RUNES_ARCH_AARCH64)
    return "arm64-apple-darwin";
  return target->triple;
}

const char *runes_target_arch_name(const RunesTarget *target) {
  return target->arch == RUNES_ARCH_AARCH64 ? "aarch64" : "x86_64";
}

const char *runes_target_os_name(const RunesTarget *target) {
  switch (target->os) {
  case RUNES_OS_LINUX: return "linux";
  case RUNES_OS_RUNES: return "runes";
  case RUNES_OS_MACOS: return "macos";
  case RUNES_OS_WINDOWS: return "windows";
  }
  return NULL;
}

const char *runes_target_env_name(const RunesTarget *target) {
  return target->env == RUNES_ENV_GNU ? "gnu" : "none";
}
