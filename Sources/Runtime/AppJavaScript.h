#ifndef APP3012_JAVASCRIPT_H
#define APP3012_JAVASCRIPT_H
#include <stdint.h>
typedef struct AppJSControl AppJSControl;
typedef struct AppJSEngine AppJSEngine;
/* Callback returns malloc/strdup memory, freed by the bridge. JSON arguments/result. */
typedef char *(*AppJSHost)(void *opaque, const char *operation, const char *arguments);
AppJSControl *appjs_control_new(void);
void appjs_control_cancel(AppJSControl *control);
void appjs_control_free(AppJSControl *control);
AppJSEngine *appjs_new(AppJSControl *control, AppJSHost host, void *opaque);
/* 0 success, 1 exception/resource failure, 2 Stop, 3 timeout. Never returns before eval unwinds. */
int appjs_eval(AppJSEngine *engine, const char *source, uint32_t timeout_ms);
const char *appjs_error(AppJSEngine *engine);
void appjs_free(AppJSEngine *engine);
int appjs_live_count(void);
#endif
