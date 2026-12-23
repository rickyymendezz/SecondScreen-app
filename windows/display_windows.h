// The extra display that the Virtual Display Driver makes, and that driver itself.
#pragma once

#ifdef __cplusplus
extern "C" {
#endif

typedef enum { EXTRA_MISSING, EXTRA_NOT_EXTENDED, EXTRA_READY } ExtraState;

ExtraState extra_state(void);
// Adds the display to the desktop, in the shape of the iPad if it can. Returns 0 if Windows refuses.
int extra_show(int device_width, int device_height);
// Takes it off the desktop. Its windows move to another display.
int extra_hide(void);

// These need administrator rights. They return 0 if it worked, 3010 if Windows has to
// restart first, or a Windows error code.
int driver_install(const wchar_t *inf);
int driver_remove(void);

#ifdef __cplusplus
}
#endif
