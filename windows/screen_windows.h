// The parts of Windows that need C++: pictures of the screen, and touch.
#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// A display, compressed for the iPad. One thread calls screen_capture and another one
// screen_next. Everything else has to happen while neither of them runs.
typedef struct Screen Screen;

typedef struct {
	int extended;                    // the display that the Virtual Display Driver adds, otherwise the main one
	int device_width, device_height; // of the iPad in pixels. The picture is never larger.
	double scale;                    // makes the picture smaller, 1 is the full size
	int bits_per_second;
	int fast; // the encoder should prefer speed
} ScreenOptions;

typedef struct {
	int left, top, width, height; // where the display is on the desktop
	int video_width, video_height;
	int is_hevc; // otherwise H.264
} ScreenInfo;

typedef struct {
	const uint8_t *data; // units behind start codes, valid until the next call
	int size;
	const uint8_t *header; // parameter sets, for an encoder that leaves them out of data
	int header_size;
	double encode_ms;
	int changes; // of the display since the picture before. More than one means that some were left out.
} ScreenPicture;

typedef enum {
	SCREEN_PICTURE,
	SCREEN_UNCHANGED, // nothing new for a moment
	SCREEN_LOST       // the display changed or is locked: close this one and open a new one
} ScreenResult;

typedef enum {
	WANT_CHANGE,
	WANT_ANYTHING, // even if nothing changed
	WANT_KEYFRAME  // the same, and a picture that needs none before it
} ScreenWant;

// Returns null and says why if it can't be done.
Screen *screen_open(const ScreenOptions *options, ScreenInfo *info, char *problem, int problem_size);
// Waits a moment for a change and hands the newest picture to the encoder.
ScreenResult screen_capture(Screen *screen, ScreenWant want);
// Waits a moment for the next compressed picture.
ScreenResult screen_next(Screen *screen, ScreenPicture *picture);
void screen_close(Screen *screen);
// Which video encoders the last screen_open tried, one per line, and what happened.
const char *screen_tried(void);
// For a check: leaves the encoder's memory to the encoder, to see whether it frees it.
void screen_keep_buffers(int keep);

typedef enum { FINGER_DOWN, FINGER_HELD, FINGER_UP } FingerState;

typedef struct {
	uint32_t id;
	int x, y; // in pixels, on the whole desktop
	FingerState state;
} Finger;

typedef struct {
	int x, y;           // in pixels, on the whole desktop
	int pressure;       // 0 to 1024
	int tilt_x, tilt_y; // in degrees, to the right and towards the person
	FingerState state;
} PenSample;

// Windows wants all fingers that are down each time. All return 0 if Windows refuses.
int send_fingers(const Finger *fingers, int count);
int send_pen(const PenSample *sample);
int send_mouse(int x, int y, FingerState state);

#ifdef __cplusplus
}
#endif
