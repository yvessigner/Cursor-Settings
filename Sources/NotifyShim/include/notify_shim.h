#pragma once

#include <dispatch/dispatch.h>
#include <stdint.h>

/// Register for a Darwin notification. The handler is copied and may be called
/// later on `queue`. Swift closures imported through @_silgen_name are treated
/// as noescape and crash when notify stores them; this C wrapper keeps the block.
uint32_t cursoradmin_notify_register(
    const char *name,
    int *out_token,
    dispatch_queue_t queue,
    void (^handler)(int token)
);

uint32_t cursoradmin_notify_cancel(int token);
