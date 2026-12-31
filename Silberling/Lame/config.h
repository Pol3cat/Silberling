/* Einstellungen für LAME 3.100 in Silberling (Quelltext von LAME ist unverändert). */
#ifndef SILBERLING_LAME_CONFIG_H
#define SILBERLING_LAME_CONFIG_H
#define PACKAGE "lame"
#define VERSION "3.100"
#define STDC_HEADERS 1
#define HAVE_ERRNO_H 1
#define HAVE_FCNTL_H 1
#define HAVE_INTTYPES_H 1
#define HAVE_LIMITS_H 1
#define HAVE_MEMCPY 1
#define HAVE_STDINT_H 1
#define HAVE_STDLIB_H 1
#define HAVE_STRCHR 1
#define HAVE_STRINGS_H 1
#define HAVE_STRING_H 1
#define HAVE_UNISTD_H 1
#define TAKEHIRO_IEEE754_HACK 1
#define USE_FAST_LOG 1
#include <stdint.h>
typedef double ieee754_float64_t;
typedef float ieee754_float32_t;
#endif
