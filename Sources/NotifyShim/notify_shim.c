#include "notify_shim.h"

#include <Block.h>
#include <notify.h>

uint32_t cursoradmin_notify_register(
    const char *name,
    int *out_token,
    dispatch_queue_t queue,
    void (^handler)(int token)
) {
    void (^copied)(int) = Block_copy(handler);
    uint32_t status = notify_register_dispatch(name, out_token, queue, ^(int token) {
        copied(token);
    });
    if (status != 0) {
        Block_release(copied);
    }
    return status;
}

uint32_t cursoradmin_notify_cancel(int token) {
    return notify_cancel(token);
}
