#define NOMINMAX
#include <windows.h>

#include "display_windows.h"

#include <algorithm>
#include <cmath>
#include <string>
#include <vector>

#include <devguid.h>
#include <newdev.h>
#include <setupapi.h>

namespace {

constexpr WCHAR adapterName[] = L"Virtual Display Driver";
constexpr WCHAR hardwareId[] = L"Root\\MttVDD\0";  // a list, so it ends with two zeros

bool findExtra(DISPLAY_DEVICEW &about) {
	bool found = false;
	DISPLAY_DEVICEW one = {};
	one.cb = sizeof one;
	for (DWORD i = 0; EnumDisplayDevicesW(nullptr, i, &one, 0); i++) {
		if (lstrcmpiW(one.DeviceString, adapterName) != 0) continue;
		if (!found) about = one;
		found = true;
		if (one.StateFlags & DISPLAY_DEVICE_ATTACHED_TO_DESKTOP) {
			about = one;
			break;
		}
	}
	return found;
}

DEVMODEW emptyMode() {
	DEVMODEW mode = {};
	mode.dmSize = sizeof mode;
	return mode;
}

// The mode with the iPad's shape that comes closest to its size.
bool findMode(const WCHAR *display, int width, int height, DEVMODEW &best) {
	const double shape = double(width) / height;
	double bestDistance = 1e9;
	DEVMODEW mode = emptyMode();
	for (DWORD i = 0; EnumDisplaySettingsExW(display, i, &mode, 0); i++) {
		if (mode.dmBitsPerPel != 32 || mode.dmPelsHeight == 0) continue;
		const double distance = 10 * std::abs(double(mode.dmPelsWidth) / mode.dmPelsHeight - shape) +
		                        std::abs(double(mode.dmPelsWidth) - width) / width +
		                        (mode.dmDisplayFrequency == 60 ? 0 : 0.05);
		if (distance < bestDistance) {
			bestDistance = distance;
			best = mode;
		}
	}
	return bestDistance < 1e9;
}

bool applyDisplays() { return ChangeDisplaySettingsExW(nullptr, nullptr, nullptr, 0, nullptr) == DISP_CHANGE_SUCCESSFUL; }

// Calls action with every device of the driver, also with one that isn't working.
template <typename Action>
void forEachDevice(Action action) {
	const HDEVINFO all = SetupDiGetClassDevsW(&GUID_DEVCLASS_DISPLAY, nullptr, nullptr, 0);
	if (all == INVALID_HANDLE_VALUE) return;
	SP_DEVINFO_DATA device = {};
	device.cbSize = sizeof device;
	for (DWORD i = 0; SetupDiEnumDeviceInfo(all, i, &device); i++) {
		WCHAR ids[512] = {};
		if (!SetupDiGetDeviceRegistryPropertyW(all, &device, SPDRP_HARDWAREID, nullptr, reinterpret_cast<BYTE *>(ids),
		                                       sizeof ids - 2 * sizeof(WCHAR), nullptr)) continue;
		for (const WCHAR *id = ids; *id; id += lstrlenW(id) + 1) {
			if (lstrcmpiW(id, hardwareId) != 0) continue;
			action(all, device);
			break;
		}
	}
	SetupDiDestroyDeviceInfoList(all);
}

// The name under which Windows keeps the driver's setup file, such as oem12.inf.
std::wstring setupFile(HDEVINFO all, SP_DEVINFO_DATA &device) {
	WCHAR name[MAX_PATH] = {};
	DWORD size = sizeof name - sizeof(WCHAR);
	const HKEY key = SetupDiOpenDevRegKey(all, &device, DICS_FLAG_GLOBAL, 0, DIREG_DRV, KEY_READ);
	if (key == INVALID_HANDLE_VALUE) return {};
	if (RegQueryValueExW(key, L"InfPath", nullptr, nullptr, reinterpret_cast<BYTE *>(name), &size) != ERROR_SUCCESS) name[0] = 0;
	RegCloseKey(key);
	return name;
}

}  // namespace

ExtraState extra_state(void) {
	DISPLAY_DEVICEW about = {};
	if (!findExtra(about)) return EXTRA_MISSING;
	return about.StateFlags & DISPLAY_DEVICE_ATTACHED_TO_DESKTOP ? EXTRA_READY : EXTRA_NOT_EXTENDED;
}

int extra_place(int *x, int *y) {
	DISPLAY_DEVICEW about = {};
	DEVMODEW now = emptyMode();
	if (!findExtra(about) || !(about.StateFlags & DISPLAY_DEVICE_ATTACHED_TO_DESKTOP) ||
	    !EnumDisplaySettingsExW(about.DeviceName, ENUM_CURRENT_SETTINGS, &now, 0)) return 0;
	*x = now.dmPosition.x;
	*y = now.dmPosition.y;
	return 1;
}

int extra_show(int deviceWidth, int deviceHeight, int x, int y) {
	DISPLAY_DEVICEW about = {};
	if (!findExtra(about)) return 0;
	if (about.StateFlags & DISPLAY_DEVICE_ATTACHED_TO_DESKTOP) return 1;  // keep what the person chose in Windows
	DEVMODEW mode = emptyMode();
	if (findMode(about.DeviceName, std::max(deviceWidth, deviceHeight), std::min(deviceWidth, deviceHeight), mode)) {
		mode.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_BITSPERPEL | DM_DISPLAYFREQUENCY | DM_POSITION;
		if (x != 0 || y != 0) {
			mode.dmPosition = {x, y};
		} else {
			mode.dmPosition = {GetSystemMetrics(SM_XVIRTUALSCREEN) + GetSystemMetrics(SM_CXVIRTUALSCREEN), 0};
		}
		if (ChangeDisplaySettingsExW(about.DeviceName, &mode, nullptr, CDS_UPDATEREGISTRY | CDS_NORESET, nullptr) == DISP_CHANGE_SUCCESSFUL) {
			applyDisplays();
		}
	}
	if (extra_state() == EXTRA_READY) return 1;
	// Windows may be showing the same picture on all displays. Then only this helps, like Windows + P.
	SetDisplayConfig(0, nullptr, 0, nullptr, SDC_APPLY | SDC_TOPOLOGY_EXTEND);
	return extra_state() == EXTRA_READY;
}

int extra_hide(void) {
	DISPLAY_DEVICEW about = {};
	if (!findExtra(about) || !(about.StateFlags & DISPLAY_DEVICE_ATTACHED_TO_DESKTOP)) return 1;
	if (about.StateFlags & DISPLAY_DEVICE_PRIMARY_DEVICE) return 0;  // someone made it the main display
	DEVMODEW now = emptyMode(), nothing = emptyMode();
	EnumDisplaySettingsExW(about.DeviceName, ENUM_CURRENT_SETTINGS, &now, 0);
	nothing.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_POSITION;
	nothing.dmPosition = now.dmPosition;
	if (ChangeDisplaySettingsExW(about.DeviceName, &nothing, nullptr, CDS_UPDATEREGISTRY | CDS_NORESET, nullptr) != DISP_CHANGE_SUCCESSFUL) return 0;
	return applyDisplays();
}

int driver_install(const wchar_t *inf) {
	bool exists = false;
	forEachDevice([&](HDEVINFO, SP_DEVINFO_DATA &) { exists = true; });
	if (exists) return ERROR_ALREADY_EXISTS;

	const HDEVINFO list = SetupDiCreateDeviceInfoList(&GUID_DEVCLASS_DISPLAY, nullptr);
	if (list == INVALID_HANDLE_VALUE) return int(GetLastError());
	SP_DEVINFO_DATA device = {};
	device.cbSize = sizeof device;
	int result = ERROR_SUCCESS;
	if (!SetupDiCreateDeviceInfoW(list, L"Display", &GUID_DEVCLASS_DISPLAY, nullptr, nullptr, DICD_GENERATE_ID, &device) ||
	    !SetupDiSetDeviceRegistryPropertyW(list, &device, SPDRP_HARDWAREID, reinterpret_cast<const BYTE *>(hardwareId), sizeof hardwareId) ||
	    !SetupDiCallClassInstaller(DIF_REGISTERDEVICE, list, &device)) {
		result = int(GetLastError());
	} else {
		// Windows itself asks here whether the person trusts the driver's publisher.
		BOOL restart = FALSE;
		if (!UpdateDriverForPlugAndPlayDevicesW(nullptr, hardwareId, inf, 0, &restart)) {
			result = int(GetLastError());
			SetupDiCallClassInstaller(DIF_REMOVE, list, &device);
		} else if (restart) {
			result = ERROR_SUCCESS_REBOOT_REQUIRED;
		}
	}
	SetupDiDestroyDeviceInfoList(list);
	return result;
}

int driver_remove(void) {
	// The compiler's library for newdev.dll doesn't list this function.
	using Uninstall = BOOL(WINAPI *)(HWND, HDEVINFO, PSP_DEVINFO_DATA, DWORD, PBOOL);
	const HMODULE library = LoadLibraryExW(L"newdev.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
	const auto uninstall = library ? reinterpret_cast<Uninstall>(reinterpret_cast<void *>(GetProcAddress(library, "DiUninstallDevice"))) : nullptr;
	if (!uninstall) return ERROR_PROC_NOT_FOUND;
	std::vector<std::wstring> files;
	int result = ERROR_SUCCESS;
	forEachDevice([&](HDEVINFO all, SP_DEVINFO_DATA &device) {
		const std::wstring file = setupFile(all, device);
		BOOL restart = FALSE;
		if (!uninstall(nullptr, all, &device, 0, &restart)) result = int(GetLastError());
		else if (restart && result == ERROR_SUCCESS) result = ERROR_SUCCESS_REBOOT_REQUIRED;
		if (!file.empty() && std::find(files.begin(), files.end(), file) == files.end()) files.push_back(file);
	});
	for (const std::wstring &file : files) {
		if (!SetupUninstallOEMInfW(file.c_str(), SUOI_FORCEDELETE, nullptr) && result == ERROR_SUCCESS) result = int(GetLastError());
	}
	return result;
}
