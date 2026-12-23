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

}  // namespace

int send_fingers(const Finger *fingers, int count) {
	static const Inject inject = find<Inject>("InjectSyntheticPointerInput");
	static const Device device = [] {
		const auto create = find<CreateDevice>("CreateSyntheticPointerDevice");
		return create ? create(PT_TOUCH, maximumFingers, noFeedback) : nullptr;
	}();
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
		switch (finger.state) {
		case FINGER_DOWN: touch.pointerInfo.pointerFlags = POINTER_FLAG_DOWN | POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT; break;
		case FINGER_HELD: touch.pointerInfo.pointerFlags = POINTER_FLAG_UPDATE | POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT; break;
		case FINGER_UP: touch.pointerInfo.pointerFlags = POINTER_FLAG_UP; break;
		}
	}
	return inject(device, contacts, count);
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
