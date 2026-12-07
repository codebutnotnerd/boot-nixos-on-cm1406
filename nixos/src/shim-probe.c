#include <stdio.h>
#include <string.h>
#include <EGL/egl.h>
#include <EGL/eglext.h>

#ifndef EGL_PLATFORM_GBM_KHR
#define EGL_PLATFORM_GBM_KHR 0x31D7
#endif

int main(void) {
    const char *ext = eglQueryString(EGL_NO_DISPLAY, EGL_EXTENSIONS);
    printf("Client extensions: %s\n", ext ? ext : "NULL");
    if (!ext || !strstr(ext, "EGL_EXT_platform_device")) {
        puts("FAIL: EGL_EXT_platform_device is missing");
        return 1;
    }
    PFNEGLQUERYDEVICESEXTPROC queryDevices =
        (PFNEGLQUERYDEVICESEXTPROC)eglGetProcAddress("eglQueryDevicesEXT");
    PFNEGLQUERYDEVICESTRINGEXTPROC queryString =
        (PFNEGLQUERYDEVICESTRINGEXTPROC)eglGetProcAddress("eglQueryDeviceStringEXT");
    PFNEGLGETPLATFORMDISPLAYEXTPROC getDisplay =
        (PFNEGLGETPLATFORMDISPLAYEXTPROC)eglGetProcAddress("eglGetPlatformDisplayEXT");
    if (!queryDevices || !queryString || !getDisplay) {
        puts("FAIL: an EGL function is missing");
        return 1;
    }
    EGLDeviceEXT device;
    EGLint count = 0;
    if (!queryDevices(1, &device, &count) || count != 1) {
        puts("FAIL: no EGL device found");
        return 1;
    }
    printf("DRM primary: %s\n", queryString(device, EGL_DRM_DEVICE_FILE_EXT));
    printf("DRM render: %s\n", queryString(device, EGL_DRM_RENDER_NODE_FILE_EXT));
    EGLDisplay display = getDisplay(EGL_PLATFORM_GBM_KHR, (void *)device, NULL);
    EGLint major, minor;
    if (display == EGL_NO_DISPLAY || !eglInitialize(display, &major, &minor)) {
        printf("FAIL: eglInitialize: 0x%x\n", eglGetError());
        return 1;
    }
    printf("EGL: %d.%d\n", major, minor);
    printf("Vendor: %s\n", eglQueryString(display, EGL_VENDOR));
    puts("SHIM TEST: PASS");
    eglTerminate(display);
    return 0;
}
