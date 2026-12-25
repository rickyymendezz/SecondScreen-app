// Passes touches on to Windows.

#include "screen_windows.h"

#include <windows.h>

namespace {

constexpr int maximumFingers = 10;

// These came with Windows 10 version 1809. The compiler doesn't know them yet.
using Device = HANDLE;
using CreateDevice = Device(WINAPI *)(POINTER_INPUT_TYPE, ULONG count, DWORD feedback);
using Inject = BOOL(WINAPI *)(Device, const POINTER_TYPE_INFO *, UINT32 count);
constexpr DWORD noFeedback = 3;  // the iPad shows a dot under each finger itself

template <typename Function>
Function find(const char *name) {
	return reinterpret_cast<Function>(reinterpret_cast<void *>(GetProcAddress(GetModuleHandleW(L"user32"), name)));
}

POINTER_FLAGS flags(FingerState state) {
	switch (state) {
	case FINGER_DOWN: return POINTER_FLAG_DOWN | POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT;
	case FINGER_HELD: return POINTER_FLAG_UPDATE | POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT;
	case FINGER_UP: break;
	}
	return POINTER_FLAG_UP;
}

Device create_device(POINTER_INPUT_TYPE type, ULONG count) {
	const auto create = find<CreateDevice>("CreateSyntheticPointerDevice");
	return create ? create(type, count, noFeedback) : nullptr;
}

}  // namespace

int send_fingers(const Finger *fingers, int count) {
	static const Inject inject = find<Inject>("InjectSyntheticPointerInput");
	static const Device device = create_device(PT_TOUCH, maximumFingers);
	if (!inject || !device || count > maximumFingers) return 0;

	// Positions count from the top left corner of all displays together.
	const LONG left = GetSystemMetrics(SM_XVIRTUALSCREEN), top = GetSystemMetrics(SM_YVIRTUALSCREEN);
	POINTER_TYPE_INFO contacts[maximumFingers] = {};
	for (int i = 0; i < count; i++) {
		const Finger &finger = fingers[i];
		contacts[i].type = PT_TOUCH;
		POINTER_TOUCH_INFO &touch = contacts[i].touchInfo;
		touch.pointerInfo.pointerType = PT_TOUCH;
		touch.pointerInfo.pointerId = finger.id;
		touch.pointerInfo.ptPixelLocation = {finger.x - left, finger.y - top};
		touch.pointerInfo.pointerFlags = flags(finger.state);
	}
	return inject(device, contacts, count);
}

int send_pen(const PenSample *sample) {
	static const Inject inject = find<Inject>("InjectSyntheticPointerInput");
	static const Device device = create_device(PT_PEN, 1);
	if (!inject || !device) return 0;

	POINTER_TYPE_INFO contact = {};
	contact.type = PT_PEN;
	POINTER_PEN_INFO &pen = contact.penInfo;
	pen.pointerInfo.pointerType = PT_PEN;
	pen.pointerInfo.ptPixelLocation = {sample->x - GetSystemMetrics(SM_XVIRTUALSCREEN),
	                                   sample->y - GetSystemMetrics(SM_YVIRTUALSCREEN)};
	pen.pointerInfo.pointerFlags = flags(sample->state);
	pen.penMask = PEN_MASK_PRESSURE | PEN_MASK_TILT_X | PEN_MASK_TILT_Y;
	pen.pressure = sample->state == FINGER_UP ? 0 : sample->pressure;
	pen.tiltX = sample->tilt_x;
	pen.tiltY = sample->tilt_y;
	return inject(device, &contact, 1);
}

int send_mouse(int x, int y, FingerState state) {
	const LONG left = GetSystemMetrics(SM_XVIRTUALSCREEN), top = GetSystemMetrics(SM_YVIRTUALSCREEN);
	const LONG width = GetSystemMetrics(SM_CXVIRTUALSCREEN), height = GetSystemMetrics(SM_CYVIRTUALSCREEN);
	INPUT input = {};
	input.type = INPUT_MOUSE;
	// Windows wants positions from 0 to 65535 across all displays. The half pixel keeps them from being rounded down.
	input.mi.dx = LONG(((x - left) + 0.5) * 65536 / width);
	input.mi.dy = LONG(((y - top) + 0.5) * 65536 / height);
	input.mi.dwFlags = MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK | MOUSEEVENTF_MOVE;
	if (state == FINGER_DOWN) input.mi.dwFlags |= MOUSEEVENTF_LEFTDOWN;
	if (state == FINGER_UP) input.mi.dwFlags |= MOUSEEVENTF_LEFTUP;
	return SendInput(1, &input, sizeof input);
}
