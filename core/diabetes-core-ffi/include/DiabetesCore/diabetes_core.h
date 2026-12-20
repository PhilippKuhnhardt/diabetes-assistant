/// The C interface of core/diabetes-core-ffi/src/lib.rs.
#ifndef DIABETES_CORE_H
#define DIABETES_CORE_H

char *core_call(const char *name, const char *args, const char *context);
void core_free(char *value);

#endif
