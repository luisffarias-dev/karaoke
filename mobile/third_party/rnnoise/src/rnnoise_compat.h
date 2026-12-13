#ifndef RNNOISE_COMPAT_H
#define RNNOISE_COMPAT_H

#ifdef _MSC_VER
#include <malloc.h>
#define RNNOISE_ARRAY(type, name, size) \
    type *name = (type *)_alloca(sizeof(type) * (size))
#else
#define RNNOISE_ARRAY(type, name, size) \
    type name[size]
#endif

#endif
