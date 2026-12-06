// Links the libraries build-deps.sh built and uses each a little, inside the simulator (docs/ipad/PLAN.md P1.1).
// Grows with deps.lock.
//
//   deps_check <folder with the app's fonts> <out.png> <cacert.pem> <fonts.conf of the app>
#include <cairo.h>
#include <curl/curl.h>
#include <ffi.h>
#include <fontconfig/fontconfig.h>
#include <gdk-pixbuf/gdk-pixbuf.h>
#include <gio/gio.h>
#include <jpeglib.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>
#include <openssl/crypto.h>
#include <openssl/sha.h>
#include <pango/pangocairo.h>
#include <png.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unicode/ucol.h>
#include <unicode/uversion.h>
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

static size_t discard(char* data, size_t size, size_t n, void* user) {
    (void)data; (void)user;
    return size * n;
}

// libcurl must have HTTPS through OpenSSL and HTTP/2, and verify a real server with the app's CA bundle (P1.2).
static int checkNetwork(const char* cacert) {
    if (curl_global_init(CURL_GLOBAL_DEFAULT) != CURLE_OK) return 10;
    const curl_version_info_data* v = curl_version_info(CURLVERSION_NOW);
    printf("curl %s, %s, nghttp2 %s\n", v->version, v->ssl_version, v->nghttp2_version ? v->nghttp2_version : "-");
    if (!(v->features & CURL_VERSION_SSL) || !(v->features & CURL_VERSION_HTTP2)) return 11;
    unsigned char digest[SHA256_DIGEST_LENGTH];
    SHA256((const unsigned char*)"abc", 3, digest);
    if (digest[0] != 0xba || digest[1] != 0x78) return 12;
    CURL* easy = curl_easy_init();
    if (!easy) return 13;
    curl_easy_setopt(easy, CURLOPT_URL, "https://music.youtube.com/");
    curl_easy_setopt(easy, CURLOPT_CAINFO, cacert);
    curl_easy_setopt(easy, CURLOPT_WRITEFUNCTION, discard);
    curl_easy_setopt(easy, CURLOPT_TIMEOUT, 30L);
    curl_easy_setopt(easy, CURLOPT_USERAGENT, "Mozilla/5.0");
    const CURLcode rc = curl_easy_perform(easy);
    long status = 0;
    curl_easy_getinfo(easy, CURLINFO_RESPONSE_CODE, &status);
    printf("GET https://music.youtube.com/ with the bundled CAs: %s, HTTP %ld\n", curl_easy_strerror(rc), status);
    curl_easy_cleanup(easy);
    if (rc != CURLE_OK || status < 200 || status >= 400) return 14;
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
static int checkText(const char* fontDir, const char* out, const char* appConf) {
    char conf[1024];
    snprintf(conf, sizeof conf, "%s/st-deps-fonts.conf", g_get_tmp_dir());
    // The app's configuration, plus the folder its fonts are in (the app adds them one by one instead).
    gchar* xml = g_markup_printf_escaped("<?xml version=\"1.0\"?><fontconfig><include>%s</include><dir>%s</dir>"
                                         "<cachedir>%s/fc</cachedir></fontconfig>",
                                         appConf, fontDir, g_get_tmp_dir());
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

// FFmpeg has what the app plays and its MP3 encoder (LAME) for downloads.
static int checkMedia(void) {
    printf("ffmpeg %s: libavformat %u, libavcodec %u, libswresample %u, libswscale %u\n", av_version_info(),
           avformat_version() >> 16, avcodec_version() >> 16, swresample_version() >> 16, swscale_version() >> 16);
    const enum AVCodecID decoders[] = {AV_CODEC_ID_AAC,  AV_CODEC_ID_MP3,  AV_CODEC_ID_OPUS, AV_CODEC_ID_VORBIS,
                                       AV_CODEC_ID_FLAC, AV_CODEC_ID_ALAC, AV_CODEC_ID_H264, AV_CODEC_ID_VP9};
    for (size_t i = 0; i < sizeof decoders / sizeof *decoders; ++i)
        if (!avcodec_find_decoder(decoders[i])) return 40 + (int)i;
    const char* demuxers[] = {"mov", "matroska", "ogg", "mp3", "aac", "flac", "wav", "hls", "mpegts"};
    for (size_t i = 0; i < sizeof demuxers / sizeof *demuxers; ++i)
        if (!av_find_input_format(demuxers[i])) {
            printf("no demuxer %s\n", demuxers[i]);
            return 50;
        }
    const AVCodec* mp3 = avcodec_find_encoder(AV_CODEC_ID_MP3);
    if (!mp3 || !av_guess_format("mp3", NULL, NULL)) return 51;
    AVCodecContext* encoder = avcodec_alloc_context3(mp3);
    encoder->sample_rate = 44100;
    encoder->bit_rate = 192000;
    encoder->sample_fmt = AV_SAMPLE_FMT_S16P;
    av_channel_layout_default(&encoder->ch_layout, 2);
    if (avcodec_open2(encoder, mp3, NULL) < 0) return 52;
    printf("mp3 encoder: %s\n", mp3->name);
    avcodec_free_context(&encoder);
    return 0;
}

// Sorting as LibrarySort does it: in the UI's locale, digits as numbers.
static int before(const UCollator* c, const char* a, const char* b) {
    UErrorCode err = U_ZERO_ERROR;
    return ucol_strcollUTF8(c, a, -1, b, -1, &err) == UCOL_LESS && U_SUCCESS(err);
}

static int checkCollation(void) {
    UErrorCode err = U_ZERO_ERROR;
    UCollator* c = ucol_open("az", &err);
    if (U_FAILURE(err)) return 60;
    ucol_setStrength(c, UCOL_SECONDARY);
    ucol_setAttribute(c, UCOL_NUMERIC_COLLATION, UCOL_ON, &err);
    if (!before(c, "Mix 2", "Mix 10")) return 61;
    if (!before(c, "e", "\xC9\x99") || !before(c, "\xC9\x99", "f")) return 62;
    ucol_close(c);
    printf("icu %s, fontconfig %d\n", U_ICU_VERSION, FcGetVersion());
    return 0;
}

// "Sans" and a Japanese sample find a font, the second one from the system's (the app's fonts have no CJK).
static int checkFontMatches(const char* fontDir) {
    FcConfig* config = FcConfigGetCurrent();
    FcPattern* sans = FcNameParse((const FcChar8*)"sans");
    FcConfigSubstitute(config, sans, FcMatchPattern);
    FcDefaultSubstitute(sans);
    FcResult result;
    FcPattern* matched = FcFontMatch(config, sans, &result);
    FcChar8 *family = NULL, *file = NULL;
    if (!matched || FcPatternGetString(matched, FC_FAMILY, 0, &family) != FcResultMatch) return 70;
    printf("fontconfig: sans -> %s\n", family);
    FcPatternDestroy(matched);
    FcPatternDestroy(sans);

    FcPattern* cjk = FcPatternCreate();
    FcCharSet* chars = FcCharSetCreate();
    FcCharSetAddChar(chars, 0x65E5);   // the sun, as in 日本
    FcPatternAddCharSet(cjk, FC_CHARSET, chars);
    FcConfigSubstitute(config, cjk, FcMatchPattern);
    FcDefaultSubstitute(cjk);
    matched = FcFontMatch(config, cjk, &result);
    FcCharSetDestroy(chars);
    if (!matched || FcPatternGetString(matched, FC_FAMILY, 0, &family) != FcResultMatch ||
        FcPatternGetString(matched, FC_FILE, 0, &file) != FcResultMatch)
        return 71;
    printf("fontconfig: U+65E5 -> %s (%s)\n", family, file);
    const int own = strncmp((const char*)file, fontDir, strlen(fontDir)) == 0;
    FcPatternDestroy(matched);
    FcPatternDestroy(cjk);
    return own ? 72 : 0;
}

int main(int argc, char** argv) {
    if (argc != 5) return 1;
    setvbuf(stdout, NULL, _IONBF, 0);
    int r = checkGlib();
    if (!r) r = checkNetwork(argv[3]);
    if (!r) r = checkImages();
    if (!r) r = checkText(argv[1], argv[2], argv[4]);
    if (!r) r = checkFontMatches(argv[1]);
    if (!r) r = checkMedia();
    if (!r) r = checkCollation();
    if (r) {
        printf("deps: FAILED (%d)\n", r);
        return r;
    }
    printf("deps: ok (glib %u.%u.%u, %s)\n", glib_major_version, glib_minor_version, glib_micro_version,
           OpenSSL_version(OPENSSL_VERSION));
    return 0;
}
