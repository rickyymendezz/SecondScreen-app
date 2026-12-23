// The program's window and its icon next to the clock.
#pragma once

#ifdef __cplusplus
extern "C" {
#endif

// The order of the choices is the same as in Go.
typedef enum { SETTING_CONTENT, SETTING_RATE, SETTING_PICTURE, SETTING_TOUCH, SETTING_COUNT } Setting;
typedef enum { STATE_WAITING, STATE_CONNECTED, STATE_PROBLEM } State;
typedef enum { ACTION_NONE, ACTION_APPLE_DEVICES, ACTION_DISPLAY_DRIVER } Action;

// Shows the window and returns when the person quits. Every choice they make goes to windowChanged.
void window_run(const int choices[SETTING_COUNT], int hidden);
// These work from any thread. Texts are UTF-8.
void window_status(const char *headline, const char *detail, State state, Action action);
// If the program is already open, shows its window. Returns 0 if there is none.
int window_show_other(void);
// If the program is open, ends it and waits for that. Returns 0 if it is still open.
int window_quit_other(void);
void window_message(const char *text);

#ifdef __cplusplus
}
#endif
