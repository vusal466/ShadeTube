// Links the libraries build-deps.sh built and uses each a little, inside the simulator (docs/ipad/PLAN.md P1.1).
// Grows with deps.lock.
#include <ffi.h>
#include <gio/gio.h>
#include <stdio.h>

static int add(int a, int b) { return a + b; }

static gboolean quit(gpointer loop) {
    g_main_loop_quit(loop);
    return G_SOURCE_REMOVE;
}

int main(void) {
    // GLib: a main loop with a timer (what Dispatcher relies on), GRegex (PCRE2) and a GObject (libffi's user).
    GMainLoop* loop = g_main_loop_new(NULL, FALSE);
    g_timeout_add(20, quit, loop);
    g_main_loop_run(loop);
    g_main_loop_unref(loop);
    if (!g_regex_match_simple("^el.c", "electra", 0, 0)) return 2;
    GCancellable* c = g_cancellable_new();
    g_object_unref(c);

    ffi_cif cif;
    ffi_type* types[2] = {&ffi_type_sint, &ffi_type_sint};
    int x = 40, y = 2;
    void* values[2] = {&x, &y};
    ffi_arg result = 0;
    if (ffi_prep_cif(&cif, FFI_DEFAULT_ABI, 2, &ffi_type_sint, types) != FFI_OK) return 3;
    ffi_call(&cif, FFI_FN(add), &result, values);
    if ((int)result != 42) return 4;

    printf("deps: ok (glib %u.%u.%u, pcre2 through GRegex, libffi call)\n", glib_major_version, glib_minor_version,
           glib_micro_version);
    return 0;
}
