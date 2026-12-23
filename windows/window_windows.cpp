#define NOMINMAX
#include "window_windows.h"

#include <algorithm>
#include <memory>
#include <string>

#include <windows.h>
#include <windowsx.h>

#include <commctrl.h>
#include <dwmapi.h>
#include <gdiplus.h>
#include <shellapi.h>

extern "C" void windowChanged(int setting, int choice);

namespace {

using Gdiplus::Color;
using Gdiplus::GraphicsPath;
using Gdiplus::REAL;
using Gdiplus::RectF;

constexpr WCHAR className[] = L"SecondScreenWindow", title[] = L"SecondScreen";
constexpr UINT messageStatus = WM_APP, messageTray = WM_APP + 1, messageShow = WM_APP + 2, messageQuit = WM_APP + 3;
constexpr int idHeadline = 10, idDetail = 11, idAction = 12, idHint = 13, idOpen = 20, idQuit = 21, idChoices = 100;

constexpr COLORREF colorBack = RGB(0x12, 0x27, 0x32), colorCard = RGB(0x1D, 0x3A, 0x48), colorHover = RGB(0x27, 0x4B, 0x5C),
                   colorText = RGB(0xF4, 0xF1, 0xE6), colorQuiet = RGB(0xA9, 0xBC, 0xC4), colorOff = RGB(0x6B, 0x80, 0x8A),
                   colorAccent = RGB(0xFF, 0xA5, 0x4A), colorOnAccent = RGB(0x1B, 0x1F, 0x22), colorProblem = RGB(0xFF, 0x7A, 0x66);

struct Choice {
	const WCHAR *name;
	int x, y, width, height;  // in pixels of a display at 100 %
	const WCHAR *hint;
};

constexpr int choicesPerSetting = 3;
constexpr Choice choices[SETTING_COUNT][choicesPerSetting] = {
    {{L"Mirror", 24, 128, 183, 92, L""}, {L"Extend", 213, 128, 183, 92, L""}, {}},
    {{L"60", 24, 266, 183, 40, L""}, {L"30", 213, 266, 183, 40, L""}, {}},
    {{L"Sharpest", 24, 352, 183, 40, L""}, {L"Smoothest", 213, 352, 183, 40, L""}, {}},
    {{L"Fingers", 24, 438, 120, 40, L"Every finger counts, as on a touch screen."},
     {L"Mouse", 150, 438, 120, 40, L"One finger is the mouse, for programs that ignore touch."},
     {L"Off", 276, 438, 120, 40, L"The iPad only shows the picture."}},
};
constexpr int windowWidth = 420, windowHeight = 528;

struct Status {
	std::wstring headline, detail;
	State state;
	Action action;
};

HWND window, buttons[SETTING_COUNT][choicesPerSetting], headline, detail, action, hint, hovered;
HFONT fontHeadline, fontText, fontButton, fontLabel;
HBRUSH brushBack;
int chosen[SETTING_COUNT];
State state;
Action offered;
bool saidWhereItIs;
UINT taskbarCreated;

std::wstring wide(const char *text) {
	std::wstring result(MultiByteToWideChar(CP_UTF8, 0, text, -1, nullptr, 0), 0);
	MultiByteToWideChar(CP_UTF8, 0, text, -1, result.data(), int(result.size()));
	result.resize(result.size() - 1);
	return result;
}

int scaled(int size) { return MulDiv(size, GetDpiForWindow(window), 96); }

Color toColor(COLORREF color) { return Color(GetRValue(color), GetGValue(color), GetBValue(color)); }

void addRounded(GraphicsPath &path, RectF r, REAL radius) {
	const REAL d = 2 * radius;
	path.AddArc(r.X, r.Y, d, d, 180, 90);
	path.AddArc(r.GetRight() - d, r.Y, d, d, 270, 90);
	path.AddArc(r.GetRight() - d, r.GetBottom() - d, d, d, 0, 90);
	path.AddArc(r.X, r.GetBottom() - d, d, d, 90, 90);
	path.CloseFigure();
}

// The small drawings above Mirror and Extend.
void drawPicture(Gdiplus::Graphics &graphics, int content, RectF box, REAL unit, COLORREF color) {
	Gdiplus::Pen pen(toColor(color), 2 * unit);
	Gdiplus::SolidBrush brush(toColor(color));
	const auto outline = [&](REAL x, REAL y, REAL w, REAL h, bool filled) {
		GraphicsPath path;
		addRounded(path, {box.X + x * unit, box.Y + y * unit, w * unit, h * unit}, 2.5f * unit);
		if (filled) graphics.FillPath(&brush, &path);
		else graphics.DrawPath(&pen, &path);
	};
	switch (content) {
	case 0:  // the same picture twice
		outline(2, 2, 30, 20, false);
		outline(24, 13, 20, 14, true);
		break;
	case 1:  // two screens side by side
		outline(0, 5, 25, 19, false);
		outline(29, 5, 19, 19, true);
		break;
	}
}

// With setting -1, it draws the button next to the status.
void drawButton(const NMCUSTOMDRAW &draw, int setting, int choice) {
	const RECT &area = draw.rc;
	const int w = area.right - area.left, h = area.bottom - area.top;
	const HDC memory = CreateCompatibleDC(draw.hdc);
	const HBITMAP bitmap = CreateCompatibleBitmap(draw.hdc, w, h);
	const HGDIOBJ oldBitmap = SelectObject(memory, bitmap);
	const RECT all = {0, 0, w, h};
	FillRect(memory, &all, brushBack);

	const HWND button = draw.hdr.hwndFrom;
	const bool isChosen = setting >= 0 && chosen[setting] == choice;
	const COLORREF back = isChosen ? colorAccent : button == hovered ? colorHover : colorCard;
	const COLORREF text = isChosen ? colorOnAccent : colorText;
	const REAL unit = REAL(GetDpiForWindow(window)) / 96;
	{
		Gdiplus::Graphics graphics(memory);
		graphics.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
		GraphicsPath path;
		addRounded(path, {1.5f * unit, 1.5f * unit, w - 3 * unit, h - 3 * unit}, 8 * unit);
		const Gdiplus::SolidBrush brush(toColor(back));
		graphics.FillPath(&brush, &path);
		// The ring shows where the keyboard is, once the person uses it.
		if (GetFocus() == button && !(SendMessageW(button, WM_QUERYUISTATE, 0, 0) & UISF_HIDEFOCUS)) {
			const Gdiplus::Pen pen(toColor(colorText), 2 * unit);
			graphics.DrawPath(&pen, &path);
		}
		if (setting == SETTING_CONTENT) drawPicture(graphics, choice, {(w - 48 * unit) / 2, 18 * unit, 0, 0}, unit, text);
	}
	SetBkMode(memory, TRANSPARENT);
	SetTextColor(memory, text);
	SelectObject(memory, fontButton);
	RECT place = all;
	WCHAR name[40];
	GetWindowTextW(button, name, int(std::size(name)));
	if (setting == SETTING_CONTENT) place.top = scaled(50);
	DrawTextW(memory, name, -1, &place, DT_CENTER | DT_VCENTER | DT_SINGLELINE);
	BitBlt(draw.hdc, area.left, area.top, w, h, memory, 0, 0, SRCCOPY);
	SelectObject(memory, oldBitmap);
	DeleteObject(bitmap);
	DeleteDC(memory);
}

void paint() {
	PAINTSTRUCT about;
	const HDC dc = BeginPaint(window, &about);
	FillRect(dc, &about.rcPaint, brushBack);
	{
		Gdiplus::Graphics graphics(dc);
		graphics.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
		const COLORREF color = state == STATE_CONNECTED ? colorAccent : state == STATE_PROBLEM ? colorProblem : colorOff;
		const Gdiplus::SolidBrush brush(toColor(color));
		graphics.FillEllipse(&brush, scaled(24), scaled(27), scaled(10), scaled(10));
	}
	SetBkMode(dc, TRANSPARENT);
	SetTextColor(dc, colorQuiet);
	SelectObject(dc, fontLabel);
	const struct { const WCHAR *text; int y; } labels[] = {
	    {L"On the iPad", 102}, {L"Frame rate (pictures a second)", 240}, {L"Picture", 326}, {L"Touch", 412}};
	for (const auto &label : labels) TextOutW(dc, scaled(25), scaled(label.y), label.text, lstrlenW(label.text));
	EndPaint(window, &about);
}

HFONT font(int size, int weight) {
	return CreateFontW(-scaled(size), 0, 0, 0, weight, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, L"Segoe UI");
}

void layOut() {
	for (const HFONT old : {fontHeadline, fontText, fontButton, fontLabel}) DeleteObject(old);
	fontHeadline = font(18, FW_SEMIBOLD);
	fontText = font(13, FW_NORMAL);
	fontButton = font(14, FW_SEMIBOLD);
	fontLabel = font(12, FW_NORMAL);
	const auto place = [](HWND control, HFONT font, int x, int y, int w, int h) {
		SendMessageW(control, WM_SETFONT, WPARAM(font), TRUE);
		SetWindowPos(control, nullptr, scaled(x), scaled(y), scaled(w), scaled(h), SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOCOPYBITS);
	};
	const bool hasAction = offered != ACTION_NONE;
	place(headline, fontHeadline, 44, 18, 352, 28);
	place(detail, fontText, 44, 47, hasAction ? 232 : 352, 40);
	place(action, fontButton, 284, 48, 112, 34);
	place(hint, fontText, 25, 488, 371, 24);
	for (int s = 0; s < SETTING_COUNT; s++) {
		for (int c = 0; c < choicesPerSetting; c++) {
			const Choice &choice = choices[s][c];
			if (buttons[s][c]) place(buttons[s][c], fontButton, choice.x, choice.y, choice.width, choice.height);
		}
	}
	RedrawWindow(window, nullptr, nullptr, RDW_INVALIDATE | RDW_ERASE | RDW_ALLCHILDREN);
}

void showChoices() {
	for (int s = 0; s < SETTING_COUNT; s++) {
		for (int c = 0; c < choicesPerSetting; c++) {
			if (!buttons[s][c]) continue;
			SendMessageW(buttons[s][c], BM_SETCHECK, chosen[s] == c ? BST_CHECKED : BST_UNCHECKED, 0);
			InvalidateRect(buttons[s][c], nullptr, FALSE);
		}
	}
	SetWindowTextW(hint, choices[SETTING_TOUCH][chosen[SETTING_TOUCH]].hint);
}

void choose(int setting, int choice) {
	if (chosen[setting] == choice) return;
	chosen[setting] = choice;
	showChoices();
	windowChanged(setting, choice);
}

void showStatus(const Status &now) {
	const bool isSameLayout = (offered == ACTION_NONE) == (now.action == ACTION_NONE);
	state = now.state;
	offered = now.action;
	SetWindowTextW(headline, now.headline.c_str());
	SetWindowTextW(detail, now.detail.c_str());
	SetWindowTextW(action, offered == ACTION_APPLE_DEVICES ? L"Open Store" : L"Get the driver");
	if (offered == ACTION_NONE && GetFocus() == action) SetFocus(buttons[SETTING_CONTENT][chosen[SETTING_CONTENT]]);
	ShowWindow(action, offered == ACTION_NONE ? SW_HIDE : SW_SHOW);
	// The rate changes every second. Drawing everything again would also count as a change of the screen.
	if (isSameLayout) {
		const RECT top = {0, 0, scaled(windowWidth), scaled(98)};
		RedrawWindow(window, &top, nullptr, RDW_INVALIDATE | RDW_ERASE | RDW_ALLCHILDREN);
	} else {
		layOut();
	}
	NOTIFYICONDATAW icon = {};
	icon.cbSize = sizeof icon;
	icon.hWnd = window;
	icon.uFlags = NIF_TIP | NIF_SHOWTIP;
	lstrcpynW(icon.szTip, (std::wstring(title) + L": " + now.headline).c_str(), int(std::size(icon.szTip)));
	Shell_NotifyIconW(NIM_MODIFY, &icon);
}

HICON programIcon(int metric) {
	return HICON(LoadImageW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(1), IMAGE_ICON, GetSystemMetrics(metric),
	                        GetSystemMetrics(metric), LR_SHARED));
}

void addTrayIcon() {
	NOTIFYICONDATAW icon = {};
	icon.cbSize = sizeof icon;
	icon.hWnd = window;
	icon.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP | NIF_SHOWTIP;
	icon.uCallbackMessage = messageTray;
	icon.hIcon = programIcon(SM_CXSMICON);
	lstrcpyW(icon.szTip, title);
	Shell_NotifyIconW(NIM_ADD, &icon);
	icon.uVersion = NOTIFYICON_VERSION_4;
	Shell_NotifyIconW(NIM_SETVERSION, &icon);
}

void removeTrayIcon() {
	NOTIFYICONDATAW icon = {};
	icon.cbSize = sizeof icon;
	icon.hWnd = window;
	Shell_NotifyIconW(NIM_DELETE, &icon);
}

void show() {
	ShowWindow(window, IsIconic(window) ? SW_RESTORE : SW_SHOW);
	SetForegroundWindow(window);
}

// Closing the window leaves the iPad running, so that a stray click can't end a show.
void hide() {
	ShowWindow(window, SW_HIDE);
	if (saidWhereItIs) return;
	saidWhereItIs = true;
	NOTIFYICONDATAW icon = {};
	icon.cbSize = sizeof icon;
	icon.hWnd = window;
	icon.uFlags = NIF_INFO;
	icon.dwInfoFlags = NIIF_INFO | NIIF_NOSOUND;
	lstrcpyW(icon.szInfoTitle, L"SecondScreen is still running");
	lstrcpyW(icon.szInfo, L"To open or quit it, right-click its icon next to the clock.");
	Shell_NotifyIconW(NIM_MODIFY, &icon);
}

void trayMenu(int x, int y) {
	const HMENU menu = CreatePopupMenu();
	AppendMenuW(menu, MF_STRING, idOpen, L"Open SecondScreen");
	SetMenuDefaultItem(menu, idOpen, FALSE);
	AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
	for (const int content : {0, 1}) {
		AppendMenuW(menu, chosen[SETTING_CONTENT] == content ? MF_CHECKED : MF_UNCHECKED, idChoices + content,
		            choices[SETTING_CONTENT][content].name);
	}
	AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
	AppendMenuW(menu, MF_STRING, idQuit, L"Quit");
	SetForegroundWindow(window);  // otherwise a click elsewhere wouldn't close the menu
	TrackPopupMenu(menu, TPM_RIGHTBUTTON, x, y, 0, window, nullptr);
	DestroyMenu(menu);
}

void command(int id) {
	switch (id) {
	case idOpen: show(); return;
	case idQuit: DestroyWindow(window); return;
	case IDCANCEL: hide(); return;  // Escape
	case idAction:
		ShellExecuteW(window, L"open",
		              offered == ACTION_APPLE_DEVICES ? L"ms-windows-store://search/?query=Apple%20Devices"
		                                              : L"https://github.com/VirtualDrivers/Virtual-Display-Driver",
		              nullptr, nullptr, SW_SHOWNORMAL);
		return;
	}
	const int choice = id - idChoices;
	if (choice >= 0 && choice < SETTING_COUNT * choicesPerSetting) choose(choice / choicesPerSetting, choice % choicesPerSetting);
}

LRESULT customDraw(const NMCUSTOMDRAW &draw) {
	if (draw.dwDrawStage != CDDS_PREPAINT) return CDRF_DODEFAULT;
	const int choice = int(draw.hdr.idFrom) - idChoices;
	if (draw.hdr.idFrom == idAction) {
		drawButton(draw, -1, 0);
		return CDRF_SKIPDEFAULT;
	}
	if (choice < 0 || choice >= SETTING_COUNT * choicesPerSetting) return CDRF_DODEFAULT;
	drawButton(draw, choice / choicesPerSetting, choice % choicesPerSetting);
	return CDRF_SKIPDEFAULT;
}

void setHovered(HWND button) {
	if (button == hovered) return;
	for (const HWND changed : {hovered, button}) {
		if (changed) InvalidateRect(changed, nullptr, FALSE);
	}
	hovered = button;
}

LRESULT CALLBACK handle(HWND from, UINT message, WPARAM w, LPARAM l) {
	switch (message) {
	case WM_PAINT: paint(); return 0;
	case WM_ERASEBKGND: return 1;
	case WM_COMMAND:
		if (HIWORD(w) <= 1) command(LOWORD(w));  // a click, a menu or a key
		return 0;
	case WM_NOTIFY: {
		const NMHDR &about = *reinterpret_cast<const NMHDR *>(l);
		if (about.code == UINT(NM_CUSTOMDRAW)) return customDraw(*reinterpret_cast<const NMCUSTOMDRAW *>(l));
		if (about.code == UINT(BCN_HOTITEMCHANGE)) {
			setHovered(reinterpret_cast<const NMBCHOTITEM *>(l)->dwFlags & HICF_ENTERING ? about.hwndFrom : nullptr);
		}
		return 0;
	}
	case WM_CTLCOLORSTATIC:
	case WM_CTLCOLORBTN:
		SetTextColor(HDC(w), HWND(l) == headline ? colorText : colorQuiet);
		SetBkColor(HDC(w), colorBack);
		return LRESULT(brushBack);
	case WM_DPICHANGED: {
		const RECT &area = *reinterpret_cast<const RECT *>(l);
		SetWindowPos(from, nullptr, area.left, area.top, area.right - area.left, area.bottom - area.top, SWP_NOZORDER | SWP_NOACTIVATE);
		layOut();
		return 0;
	}
	case WM_CLOSE: hide(); return 0;
	case WM_DESTROY:
		removeTrayIcon();
		PostQuitMessage(0);
		return 0;
	case messageStatus: showStatus(*std::unique_ptr<Status>(reinterpret_cast<Status *>(l))); return 0;
	case messageShow: show(); return 0;
	case messageQuit: DestroyWindow(from); return 0;
	case messageTray:
		if (LOWORD(l) == NIN_SELECT || LOWORD(l) == NIN_KEYSELECT) show();
		if (LOWORD(l) == WM_CONTEXTMENU) trayMenu(GET_X_LPARAM(w), GET_Y_LPARAM(w));
		return 0;
	}
	if (message == taskbarCreated && taskbarCreated != 0) addTrayIcon();  // Explorer was restarted
	return DefWindowProcW(from, message, w, l);
}

void create() {
	const HINSTANCE program = GetModuleHandleW(nullptr);
	WNDCLASSEXW about = {};
	about.cbSize = sizeof about;
	about.lpfnWndProc = handle;
	about.hInstance = program;
	about.hIcon = programIcon(SM_CXICON);
	about.hIconSm = programIcon(SM_CXSMICON);
	about.hCursor = LoadCursorW(nullptr, IDC_ARROW);
	about.lpszClassName = className;
	RegisterClassExW(&about);
	constexpr DWORD style = WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX | WS_CLIPCHILDREN;
	window = CreateWindowExW(WS_EX_CONTROLPARENT, className, title, style, CW_USEDEFAULT, CW_USEDEFAULT, 0, 0, nullptr, nullptr, program, nullptr);
	RECT area = {0, 0, scaled(windowWidth), scaled(windowHeight)};
	AdjustWindowRectExForDpi(&area, style, FALSE, 0, GetDpiForWindow(window));
	SetWindowPos(window, nullptr, 0, 0, area.right - area.left, area.bottom - area.top, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
	const BOOL dark = TRUE;
	DwmSetWindowAttribute(window, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, &dark, sizeof dark);

	const auto control = [&](const WCHAR *kind, const WCHAR *text, DWORD more, int id) {
		return CreateWindowExW(0, kind, text, WS_CHILD | more, 0, 0, 0, 0, window, HMENU(INT_PTR(id)), program, nullptr);
	};
	headline = control(L"STATIC", L"Starting", WS_VISIBLE | SS_ENDELLIPSIS | SS_NOPREFIX, idHeadline);
	detail = control(L"STATIC", L"", WS_VISIBLE | SS_NOPREFIX, idDetail);
	action = control(L"BUTTON", L"", WS_TABSTOP | BS_PUSHBUTTON, idAction);
	for (int s = 0; s < SETTING_COUNT; s++) {
		for (int c = 0; c < choicesPerSetting; c++) {
			if (!choices[s][c].name) continue;
			buttons[s][c] = control(L"BUTTON", choices[s][c].name,
			                        WS_VISIBLE | BS_AUTORADIOBUTTON | BS_PUSHLIKE | (c == 0 ? WS_GROUP | WS_TABSTOP : 0),
			                        idChoices + s * choicesPerSetting + c);
		}
	}
	hint = control(L"STATIC", L"", WS_VISIBLE | WS_GROUP | SS_NOPREFIX, idHint);
}

}  // namespace

void window_run(const int choicesNow[SETTING_COUNT], int hidden) {
	std::copy(choicesNow, choicesNow + SETTING_COUNT, chosen);
	const INITCOMMONCONTROLSEX controls = {sizeof controls, ICC_STANDARD_CLASSES};
	InitCommonControlsEx(&controls);
	Gdiplus::GdiplusStartupInput input;
	ULONG_PTR token = 0;
	Gdiplus::GdiplusStartup(&token, &input, nullptr);
	brushBack = CreateSolidBrush(colorBack);
	taskbarCreated = RegisterWindowMessageW(L"TaskbarCreated");
	create();
	showChoices();
	layOut();
	addTrayIcon();
	windowChanged(-1, 0);
	if (!hidden) show();
	MSG message;
	while (GetMessageW(&message, nullptr, 0, 0) > 0) {
		if (IsDialogMessageW(window, &message)) continue;
		TranslateMessage(&message);
		DispatchMessageW(&message);
	}
}

void window_status(const char *headlineNow, const char *detailNow, State stateNow, Action actionNow) {
	auto now = std::make_unique<Status>(Status{wide(headlineNow), wide(detailNow), stateNow, actionNow});
	if (PostMessageW(window, messageStatus, 0, LPARAM(now.get()))) now.release();
}

int window_show_other(void) {
	const HWND other = FindWindowW(className, nullptr);
	if (!other) return 0;
	DWORD process = 0;
	GetWindowThreadProcessId(other, &process);
	AllowSetForegroundWindow(process);
	return PostMessageW(other, messageShow, 0, 0);
}

void window_message(const char *text) { MessageBoxW(nullptr, wide(text).c_str(), title, MB_OK | MB_ICONINFORMATION); }

int window_quit_other(void) {
	const HWND other = FindWindowW(className, nullptr);
	if (!other) return 1;
	DWORD process = 0;
	GetWindowThreadProcessId(other, &process);
	const HANDLE running = OpenProcess(SYNCHRONIZE, FALSE, process);
	PostMessageW(other, messageQuit, 0, 0);
	if (!running) return 0;
	const bool ended = WaitForSingleObject(running, 10'000) == WAIT_OBJECT_0;
	CloseHandle(running);
	return ended;
}
