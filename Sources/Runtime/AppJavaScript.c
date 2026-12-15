#include "AppJavaScript.h"
#include "quickjs.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

struct AppJSControl { atomic_int reason; };
struct AppJSEngine {
    JSRuntime *runtime;
    JSContext *context;
    AppJSControl *control;
    AppJSHost host;
    void *opaque;
    uint64_t deadline;
    unsigned native_calls;
    char error[4096];
};
static atomic_int live_count = 0;
static uint64_t now_ns(void) {
    struct timespec value;
    clock_gettime(CLOCK_MONOTONIC, &value);
    return (uint64_t)value.tv_sec * 1000000000ull + value.tv_nsec;
}
AppJSControl *appjs_control_new(void) {
    AppJSControl *value = calloc(1, sizeof(*value));
    if (value) atomic_init(&value->reason, 0);
    return value;
}
void appjs_control_cancel(AppJSControl *value) {
    int expected = 0;
    if (value) atomic_compare_exchange_strong(&value->reason, &expected, 2);
}
void appjs_control_free(AppJSControl *value) { free(value); }
static int interrupt(JSRuntime *runtime, void *opaque) {
    (void)runtime;
    AppJSEngine *engine = opaque;
    if (atomic_load(&engine->control->reason)) return 1;
    if (engine->deadline && now_ns() >= engine->deadline) {
        int expected = 0;
        atomic_compare_exchange_strong(&engine->control->reason, &expected, 3);
        return 1;
    }
    return 0;
}
static JSValue host_call(JSContext *context, JSValueConst this_value, int argc, JSValueConst *argv) {
    (void)this_value;
    AppJSEngine *engine = JS_GetContextOpaque(context);
    if (interrupt(engine->runtime, engine)) return JS_ThrowInternalError(context, "interrupted");
    if (argc != 2) return JS_ThrowTypeError(context, "native bridge requires operation and JSON arguments");
    size_t op_length = 0, arg_length = 0;
    const char *op = JS_ToCStringLen(context, &op_length, argv[0]);
    if (!op) return JS_EXCEPTION;
    const char *arguments = JS_ToCStringLen(context, &arg_length, argv[1]);
    if (!arguments) {
        JS_FreeCString(context, op);
        return JS_EXCEPTION;
    }
    char *reply = NULL;
    if (strcmp(op, "log") != 0) {
        if (engine->native_calls >= 256) {
            JS_FreeCString(context, op); JS_FreeCString(context, arguments);
            return JS_ThrowRangeError(context, "native operation budget exceeded (256 per turn)");
        }
        ++engine->native_calls;
    }
    if (op_length <= 64 && arg_length <= 1048576 && engine->host) reply = engine->host(engine->opaque, op, arguments);
    JS_FreeCString(context, op);
    JS_FreeCString(context, arguments);
    if (interrupt(engine->runtime, engine)) { free(reply); return JS_ThrowInternalError(context, "interrupted"); }
    if (!reply) return JS_ThrowInternalError(context, "native bridge unavailable or payload limit exceeded");
    size_t length = strlen(reply);
    JSValue result = length <= 4194304 ? JS_NewStringLen(context, reply, length) : JS_ThrowRangeError(context, "native reply exceeds 4 MiB");
    free(reply);
    return result;
}
AppJSEngine *appjs_new(AppJSControl *control, AppJSHost host, void *opaque) {
    if (!control || atomic_load(&control->reason)) return NULL;
    if (atomic_fetch_add(&live_count, 1) >= 4) { atomic_fetch_sub(&live_count, 1); return NULL; }
    AppJSEngine *engine = calloc(1, sizeof(*engine));
    if (!engine) { atomic_fetch_sub(&live_count, 1); return NULL; }
    engine->control = control; engine->host = host; engine->opaque = opaque;
    engine->runtime = JS_NewRuntime();
    if (!engine->runtime) { appjs_free(engine); return NULL; }
    JS_SetMemoryLimit(engine->runtime, 32 * 1024 * 1024);
    JS_SetMaxStackSize(engine->runtime, 128 * 1024);
    JS_SetCanBlock(engine->runtime, 0); /* Atomics.wait must not bypass cancellation. */
    JS_SetInterruptHandler(engine->runtime, interrupt, engine);
    engine->context = JS_NewContext(engine->runtime);
    if (!engine->context) { appjs_free(engine); return NULL; }
    JS_SetContextOpaque(engine->context, engine);
    JSValue global = JS_GetGlobalObject(engine->context);
    JSValue host_fn = JS_NewCFunction(engine->context, host_call, "__3012Native", 2);
    if (JS_IsException(host_fn) || JS_SetPropertyStr(engine->context, global, "__3012Native", host_fn) < 0) {
        JS_FreeValue(engine->context, global);
        appjs_free(engine);
        return NULL;
    }
    JS_FreeValue(engine->context, global);
    return engine;
}
static void capture_exception(AppJSEngine *engine) {
    JSValue exception = JS_GetException(engine->context);
    if (atomic_load(&engine->control->reason)) {
        snprintf(engine->error, sizeof(engine->error), "%s", "JavaScript execution interrupted");
        JS_FreeValue(engine->context, exception);
        return;
    }
    const char *message = JS_ToCString(engine->context, exception);
    if (!message) {
        JS_FreeValue(engine->context, JS_GetException(engine->context));
    }
    snprintf(engine->error, sizeof(engine->error), "%s", message ? message : "JavaScript exception/resource limit");
    if (message) JS_FreeCString(engine->context, message);
    JS_FreeValue(engine->context, exception);
}
int appjs_eval(AppJSEngine *engine, const char *source, uint32_t timeout_ms) {
    if (!engine || !source) return 1;
    int reason = atomic_load(&engine->control->reason);
    if (reason) return reason;
    engine->deadline = now_ns() + (uint64_t)(timeout_ms ? timeout_ms : 1) * 1000000ull;
    engine->error[0] = 0;
    engine->native_calls = 0;
    JS_UpdateStackTop(engine->runtime); /* Dispatch serial queues can move between OS threads. */
    JSValue result = JS_Eval(engine->context, source, strlen(source), "3012-local.js", JS_EVAL_TYPE_GLOBAL);
    int failed = JS_IsException(result);
    JS_FreeValue(engine->context, result);
    if (failed) capture_exception(engine);
    while (!failed && JS_IsJobPending(engine->runtime)) {
        if (interrupt(engine->runtime, engine)) break;
        JSContext *context = NULL;
        if (JS_ExecutePendingJob(engine->runtime, &context) < 0) { failed = 1; capture_exception(engine); }
    }
    /* Includes time spent in native callbacks and Promise jobs. Cancellation is sticky. */
    interrupt(engine->runtime, engine);
    reason = atomic_load(&engine->control->reason);
    engine->deadline = 0;
    return reason ? reason : failed;
}
const char *appjs_error(AppJSEngine *engine) { return engine ? engine->error : "Runtime unavailable"; }
void appjs_free(AppJSEngine *engine) {
    if (!engine) return;
    if (engine->runtime) JS_UpdateStackTop(engine->runtime);
    if (engine->context) JS_FreeContext(engine->context);
    if (engine->runtime) JS_FreeRuntime(engine->runtime);
    free(engine);
    atomic_fetch_sub(&live_count, 1);
}
int appjs_live_count(void) { return atomic_load(&live_count); }
