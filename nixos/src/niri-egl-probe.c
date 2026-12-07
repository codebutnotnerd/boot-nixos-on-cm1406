#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef void *(*get_proc_t)(const char *);
typedef const char *(*query_string_t)(void *, int32_t);
typedef void *(*platform_display_t)(uint32_t, void *, const int32_t *);
typedef uint32_t (*initialize_t)(void *, int32_t *, int32_t *);
typedef uint32_t (*bind_api_t)(uint32_t);
typedef uint32_t (*choose_config_t)(void *, const int32_t *, void **, int32_t, int32_t *);
typedef void *(*create_context_t)(void *, void *, void *, const int32_t *);
typedef uint32_t (*make_current_t)(void *, void *, void *, void *);
typedef uint32_t (*display_attrib_t)(void *, int32_t, intptr_t *);
typedef const char *(*device_string_t)(void *, int32_t);
typedef const unsigned char *(*gl_string_t)(uint32_t);

static int has_word(const char *list, const char *word) {
  size_t n = strlen(word);
  const char *p = list;
  while (p && (p = strstr(p, word))) {
    if ((p == list || p[-1] == ' ') && (p[n] == ' ' || p[n] == '\0')) return 1;
    p += n;
  }
  return 0;
}

static int fail(const char *why) {
  printf("niri-egl-probe: FAIL %s\n", why);
  return 1;
}

int main(void) {
  void *mali = dlopen("libmali.so.0", RTLD_NOW | RTLD_GLOBAL);
  if (!mali) return fail(dlerror());
  void *lib = dlopen("libEGL.so.1", RTLD_NOW | RTLD_LOCAL);
  if (!lib) return fail(dlerror());
  query_string_t query = (query_string_t)dlsym(lib, "eglQueryString");
  get_proc_t get_proc = (get_proc_t)dlsym(lib, "eglGetProcAddress");
  if (!query || !get_proc) return fail("libEGL.so.1 lacks eglQueryString or eglGetProcAddress");
  Dl_info where;
  if (dladdr((void *)query, &where) && where.dli_fname) printf("niri-egl-probe: libEGL.so.1 = %s\n", where.dli_fname);
  get_proc_t reloaded = (get_proc_t)get_proc("eglGetProcAddress");
  if (!reloaded || reloaded != get_proc) return fail("eglGetProcAddress self-reload bypassed the shim");
  get_proc = reloaded;
  query_string_t reloaded_query = (query_string_t)get_proc("eglQueryString");
  if (!reloaded_query || reloaded_query != query) return fail("eglQueryString reload bypassed the shim");
  query = reloaded_query;
  const char *client = query(NULL, 0x3055);
  if (!client) return fail("no EGL client extensions");
  if (!has_word(client, "EGL_KHR_platform_gbm") && !has_word(client, "EGL_MESA_platform_gbm")) return fail("no GBM platform (shim not active)");
  if (!has_word(client, "EGL_EXT_device_query")) return fail("no EGL_EXT_device_query");
  platform_display_t platform_display = (platform_display_t)get_proc("eglGetPlatformDisplayEXT");
  if (!platform_display) return fail("no eglGetPlatformDisplayEXT");
  static int gbm_stand_in;
  const int32_t none[] = {0x3038};
  void *dpy = platform_display(0x31D7, &gbm_stand_in, none);
  if (!dpy) return fail("GBM platform display refused");
  initialize_t initialize = (initialize_t)dlsym(lib, "eglInitialize");
  int32_t major = 0, minor = 0;
  if (!initialize || !initialize(dpy, &major, &minor)) return fail("eglInitialize failed");
  printf("niri-egl-probe: EGL %d.%d\n", major, minor);
  const char *dext = query(dpy, 0x3055);
  if (!dext || !has_word(dext, "EGL_EXT_image_dma_buf_import")) return fail("no EGL_EXT_image_dma_buf_import");
  if (!has_word(dext, "EGL_KHR_surfaceless_context")) return fail("no EGL_KHR_surfaceless_context");
  if (!has_word(dext, "EGL_EXT_image_dma_buf_import_modifiers")) printf("niri-egl-probe: note: no dmabuf modifiers extension\n");
  display_attrib_t display_attrib = (display_attrib_t)get_proc("eglQueryDisplayAttribEXT");
  device_string_t device_string = (device_string_t)get_proc("eglQueryDeviceStringEXT");
  intptr_t device = 0;
  if (!display_attrib || !device_string || !display_attrib(dpy, 0x322C, &device) || !device) return fail("no EGL device for the display");
  const char *devext = device_string((void *)device, 0x3055);
  if (!devext) return fail("no EGL device extensions");
  if (has_word(devext, "EGL_MESA_device_software")) return fail("software EGL device (niri refuses it)");
  const char *node = device_string((void *)device, 0x3377);
  printf("niri-egl-probe: render node %s\n", node ? node : "(none)");
  bind_api_t bind_api = (bind_api_t)dlsym(lib, "eglBindAPI");
  choose_config_t choose_config = (choose_config_t)dlsym(lib, "eglChooseConfig");
  create_context_t create_context = (create_context_t)dlsym(lib, "eglCreateContext");
  make_current_t make_current = (make_current_t)dlsym(lib, "eglMakeCurrent");
  if (!bind_api || !choose_config || !create_context || !make_current) return fail("core EGL functions missing");
  if (!bind_api(0x30A0)) return fail("eglBindAPI(GLES) failed");
  const int32_t config_attrs[] = {0x3040, 0x40, 0x3038};
  void *config = NULL;
  int32_t count = 0;
  if (!choose_config(dpy, config_attrs, &config, 1, &count) || count < 1) {
    const int32_t es2_attrs[] = {0x3040, 0x4, 0x3038};
    if (!choose_config(dpy, es2_attrs, &config, 1, &count) || count < 1) return fail("no GLES config");
  }
  const int32_t ctx_attrs[] = {0x3098, 3, 0x3038};
  void *ctx = create_context(dpy, config, NULL, ctx_attrs);
  if (!ctx) {
    const int32_t ctx2_attrs[] = {0x3098, 2, 0x3038};
    ctx = create_context(dpy, config, NULL, ctx2_attrs);
  }
  if (!ctx) return fail("eglCreateContext failed");
  if (!make_current(dpy, NULL, NULL, ctx)) return fail("surfaceless eglMakeCurrent failed");
  gl_string_t gl_string = (gl_string_t)get_proc("glGetString");
  if (!gl_string) gl_string = (gl_string_t)dlsym(lib, "glGetString");
  if (!gl_string) return fail("no glGetString");
  const char *renderer = (const char *)gl_string(0x1F01);
  const char *version = (const char *)gl_string(0x1F02);
  const char *glext = (const char *)gl_string(0x1F03);
  printf("niri-egl-probe: renderer %s\n", renderer ? renderer : "(none)");
  printf("niri-egl-probe: version %s\n", version ? version : "(none)");
  if (!renderer || strstr(renderer, "llvmpipe") || strstr(renderer, "softpipe")) return fail("not the GPU");
  if (!glext || !has_word(glext, "GL_EXT_texture_format_BGRA8888")) return fail("no GL_EXT_texture_format_BGRA8888");
  if (!has_word(glext, "GL_OES_EGL_image")) return fail("no GL_OES_EGL_image");
  printf("niri-egl-probe: OK\n");
  return 0;
}
