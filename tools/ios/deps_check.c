// Links the libraries build-deps.sh built and uses each a little, inside the simulator (docs/ipad/PLAN.md P1.1).
// Grows with deps.lock.
//
//   deps_check <folder with the app's fonts> <out.png>
#include <cairo.h>
#include <curl/curl.h>
#include <ffi.h>
#include <gdk-pixbuf/gdk-pixbuf.h>
#include <gio/gio.h>
#include <jpeglib.h>
#include <openssl/crypto.h>
#include <openssl/sha.h>
#include <pango/pangocairo.h>
#include <png.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <webp/decode.h>

static int add(int a, int b) { return a + b; }

static gboolean quit(gpointer loop) {
    g_main_loop_quit(loop);
    return G_SOURCE_REMOVE;
}

// A main loop with a timer (what Dispatcher relies on), GRegex (PCRE2) and libffi (GObject's closures).
static int checkGlib(void) {
    GMainLoop* loop = g_main_loop_new(NULL, FALSE);
    g_timeout_add(20, quit, loop);
    g_main_loop_run(loop);
    g_main_loop_unref(loop);
    if (!g_regex_match_simple("^el.c", "electra", 0, 0)) return 2;

    ffi_cif cif;
    ffi_type* types[2] = {&ffi_type_sint, &ffi_type_sint};
    int x = 40, y = 2;
    void* values[2] = {&x, &y};
    ffi_arg result = 0;
    if (ffi_prep_cif(&cif, FFI_DEFAULT_ABI, 2, &ffi_type_sint, types) != FFI_OK) return 3;
    ffi_call(&cif, FFI_FN(add), &result, values);
    return (int)result == 42 ? 0 : 4;
}

// libcurl must have HTTPS through OpenSSL and HTTP/2. A transfer waits for the CA bundle (P1.2).
static int checkNetwork(void) {
    if (curl_global_init(CURL_GLOBAL_DEFAULT) != CURLE_OK) return 10;
    const curl_version_info_data* v = curl_version_info(CURLVERSION_NOW);
    printf("curl %s, %s, nghttp2 %s\n", v->version, v->ssl_version, v->nghttp2_version ? v->nghttp2_version : "-");
    if (!(v->features & CURL_VERSION_SSL) || !(v->features & CURL_VERSION_HTTP2)) return 11;
    unsigned char digest[SHA256_DIGEST_LENGTH];
    SHA256((const unsigned char*)"abc", 3, digest);
    if (digest[0] != 0xba || digest[1] != 0x78) return 12;
    curl_global_cleanup();
    return 0;
}

static int checkImages(void) {
    printf("libpng %s, libjpeg-turbo API %d, libwebp %x, gdk-pixbuf %s\n", png_get_libpng_ver(NULL), JPEG_LIB_VERSION,
           WebPGetDecoderVersion(), gdk_pixbuf_version);
    GSList* formats = gdk_pixbuf_get_formats();
    guint n = g_slist_length(formats);
    g_slist_free(formats);
    return n >= 3 ? 0 : 20;
}

// Shapes and draws a line with one of the app's bundled fonts, as gfx/Text_pango.cpp will.
static int checkText(const char* fontDir, const char* out) {
    char conf[1024];
    snprintf(conf, sizeof conf, "%s/st-deps-fonts.conf", g_get_tmp_dir());
    gchar* xml = g_markup_printf_escaped("<?xml version=\"1.0\"?><fontconfig><dir>%s</dir><cachedir>%s/fc</cachedir>"
                                         "</fontconfig>",
                                         fontDir, g_get_tmp_dir());
    if (!g_file_set_contents(conf, xml, -1, NULL)) return 30;
    g_free(xml);
    setenv("FONTCONFIG_FILE", conf, 1);

    cairo_surface_t* surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, 720, 160);
    cairo_t* cr = cairo_create(surface);
    cairo_set_source_rgb(cr, 0.06, 0.05, 0.04);
    cairo_paint(cr);
    PangoLayout* layout = pango_cairo_create_layout(cr);
    PangoFontDescription* font = pango_font_description_from_string("Bricolage Grotesque Bold 48");
    pango_layout_set_font_description(layout, font);
    pango_layout_set_text(layout, "Electra \xC9\x99\xC4\x9F\xC4\xB1\xC5\x9F", -1);
    cairo_set_source_rgb(cr, 0.87, 1.0, 0.28);
    cairo_move_to(cr, 32, 32);
    pango_cairo_show_layout(cr, layout);

    PangoContext* context = pango_layout_get_context(layout);
    PangoFont* loaded = pango_context_load_font(context, font);
    if (!loaded) return 31;
    PangoFontDescription* actual = pango_font_describe(loaded);
    gchar* name = pango_font_description_to_string(actual);
    printf("pango %s, cairo %s, font used: %s, unknown glyphs: %d\n", pango_version_string(), cairo_version_string(),
           name, pango_layout_get_unknown_glyphs_count(layout));
    if (!g_str_has_prefix(name, "Bricolage")) return 32;
    if (pango_layout_get_unknown_glyphs_count(layout) != 0) return 33;
    if (cairo_surface_write_to_png(surface, out) != CAIRO_STATUS_SUCCESS) return 34;
    g_free(name);
    pango_font_description_free(actual);
    g_object_unref(loaded);
    pango_font_description_free(font);
    g_object_unref(layout);
    cairo_destroy(cr);
    cairo_surface_destroy(surface);
    return 0;
}

int main(int argc, char** argv) {
    if (argc != 3) return 1;
    setvbuf(stdout, NULL, _IONBF, 0);
    int r = checkGlib();
    if (!r) r = checkNetwork();
    if (!r) r = checkImages();
    if (!r) r = checkText(argv[1], argv[2]);
    if (r) {
        printf("deps: FAILED (%d)\n", r);
        return r;
    }
    printf("deps: ok (glib %u.%u.%u, %s)\n", glib_major_version, glib_minor_version, glib_micro_version,
           OpenSSL_version(OPENSSL_VERSION));
    return 0;
}
