// Takes pictures of a display and compresses them with the PC's video hardware.

#define NOMINMAX
#include "screen_windows.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <deque>
#include <memory>
#include <string>
#include <vector>

#include <windows.h>

#include <codecapi.h>
#include <d3d10.h>
#include <d3d11_1.h>
#include <dxgi1_2.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mftransform.h>
#include <wrl/client.h>

using Microsoft::WRL::ComPtr;

namespace {

std::string tried;  // for screen_tried

constexpr UINT32 frameRate = 60;
constexpr DWORD encoderPatience = 500;  // ms, far longer than any working encoder needs
constexpr DWORD moment = 100;           // ms, how long to wait for something that may not come
constexpr LONG pointerSize = 256;       // the largest mouse pointer that is drawn, in pixels

struct Failure {
	const char *step;
	HRESULT code;
};

// Takes over a reference. MinGW's ComPtr::Attach adds another one, so that the object is never freed.
template <class T> void adopt(ComPtr<T> &pointer, T *object) { *pointer.ReleaseAndGetAddressOf() = object; }

void check(HRESULT code, const char *step) {
	if (FAILED(code)) throw Failure{step, code};
}

// Whether a display is the one from the Virtual Display Driver, and not from another program.
bool isVirtualDisplay(const WCHAR *name) {
	DISPLAY_DEVICEW about = {};
	about.cb = sizeof about;
	for (DWORD i = 0; EnumDisplayDevicesW(nullptr, i, &about, 0); i++) {
		if (lstrcmpiW(about.DeviceName, name) == 0) return lstrcmpiW(about.DeviceString, L"Virtual Display Driver") == 0;
	}
	return false;
}

double milliseconds() {
	LARGE_INTEGER count, frequency;
	QueryPerformanceCounter(&count);
	QueryPerformanceFrequency(&frequency);
	return 1000.0 * count.QuadPart / frequency.QuadPart;
}

// A hardware encoder works on its own. It says when it wants a picture and when it has one ready.
class EncoderEvents final : public IMFAsyncCallback {
public:
	explicit EncoderEvents(ComPtr<IMFMediaEventGenerator> source) : source(source) {
		check(source->BeginGetEvent(this, nullptr), "listen to the video encoder");
	}

	bool waitForInput() { return wait(wantsInput, encoderPatience); }
	bool waitForOutput() { return wait(hasOutput, moment); }

	STDMETHODIMP Invoke(IMFAsyncResult *result) override {
		AcquireSRWLockShared(&lock);
		const ComPtr<IMFMediaEventGenerator> from = source;
		ReleaseSRWLockShared(&lock);
		ComPtr<IMFMediaEvent> event;
		if (!from || FAILED(from->EndGetEvent(result, &event))) return S_OK;  // the encoder was shut down
		MediaEventType type = MEUnknown;
		event->GetType(&type);
		AcquireSRWLockExclusive(&lock);
		if (type == METransformNeedInput) wantsInput++;
		if (type == METransformHaveOutput) hasOutput++;
		ReleaseSRWLockExclusive(&lock);
		WakeAllConditionVariable(&changed);
		from->BeginGetEvent(this, nullptr);
		return S_OK;
	}

	// The encoder holds on to this while it is waiting for an event. If this kept
	// holding the encoder, neither would ever be freed.
	void stop() {
		ComPtr<IMFMediaEventGenerator> last;
		AcquireSRWLockExclusive(&lock);
		last.Swap(source);
		ReleaseSRWLockExclusive(&lock);
	}

	STDMETHODIMP GetParameters(DWORD *, DWORD *) override { return E_NOTIMPL; }
	STDMETHODIMP_(ULONG) AddRef() override { return InterlockedIncrement(&references); }
	STDMETHODIMP_(ULONG) Release() override {
		const ULONG left = InterlockedDecrement(&references);
		if (left == 0) delete this;
		return left;
	}
	STDMETHODIMP QueryInterface(REFIID id, void **object) override {
		if (id != IID_IUnknown && id != IID_IMFAsyncCallback) {
			*object = nullptr;
			return E_NOINTERFACE;
		}
		*object = this;
		AddRef();
		return S_OK;
	}

private:
	bool wait(int &count, DWORD patience) {
		AcquireSRWLockExclusive(&lock);
		while (count == 0 && SleepConditionVariableSRW(&changed, &lock, patience, 0)) {}
		const bool arrived = count > 0;
		if (arrived) count--;
		ReleaseSRWLockExclusive(&lock);
		return arrived;
	}

	ComPtr<IMFMediaEventGenerator> source;
	SRWLOCK lock = SRWLOCK_INIT;
	CONDITION_VARIABLE changed = CONDITION_VARIABLE_INIT;
	int wantsInput = 0, hasOutput = 0;
	LONG references = 1;
};

// What is known about a picture while it is compressed.
struct Compressing {
	double since;  // ms
	int changes;   // of the display, up to this picture
};

class Lock {
public:
	explicit Lock(SRWLOCK &lock) : lock(lock) { AcquireSRWLockExclusive(&lock); }
	~Lock() { ReleaseSRWLockExclusive(&lock); }
	Lock(const Lock &) = delete;

private:
	SRWLOCK &lock;
};

// One thread hands pictures in while another takes them out compressed. So the next
// picture doesn't have to wait until the encoder is done with the one before.
class Encoder {
public:
	Encoder(ComPtr<IMFActivate> source, ComPtr<IMFTransform> transform, IMFDXGIDeviceManager *graphics, const GUID &format,
	        UINT32 width, UINT32 height, UINT32 bitsPerSecond, bool fast)
	    : source(source), transform(transform) {
		UINT32 isHardware = FALSE;
		ComPtr<IMFAttributes> attributes;
		if (SUCCEEDED(transform->GetAttributes(&attributes))) {
			attributes->SetUINT32(MF_LOW_LATENCY, TRUE);
			attributes->GetUINT32(MF_TRANSFORM_ASYNC, &isHardware);
			if (isHardware) attributes->SetUINT32(MF_TRANSFORM_ASYNC_UNLOCK, TRUE);
		}
		if (isHardware) {
			check(transform->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, reinterpret_cast<ULONG_PTR>(graphics)),
			      "connect the video encoder to the graphics chip");
		}
		if (FAILED(transform->GetStreamIDs(1, &input, 1, &output))) input = output = 0;

		// An encoder may not know all of these. It works without them, only slower or larger.
		transform->QueryInterface(IID_ICodecAPI, reinterpret_cast<void **>(options.GetAddressOf()));
		set(CODECAPI_AVLowLatencyMode, true);
		set(CODECAPI_AVEncMPVDefaultBPictureCount, 0u);
		if (fast) set(CODECAPI_AVEncCommonQualityVsSpeed, 0u);
		set(CODECAPI_AVEncCommonRateControlMode, static_cast<UINT32>(eAVEncCommonRateControlMode_UnconstrainedVBR));
		set(CODECAPI_AVEncCommonMeanBitRate, bitsPerSecond);
		set(CODECAPI_AVEncMPVGOPSize, 10 * frameRate);  // the cable loses nothing, so full pictures are rarely needed

		const bool isHEVC = format == MFVideoFormat_HEVC;
		ComPtr<IMFMediaType> compressed = videoType(format, width, height);
		compressed->SetUINT32(MF_MT_AVG_BITRATE, bitsPerSecond);
		compressed->SetUINT32(MF_MT_MPEG2_PROFILE, isHEVC ? UINT32(eAVEncH265VProfile_Main_420_8) : UINT32(eAVEncH264VProfile_High));
		check(transform->SetOutputType(output, compressed.Get(), 0), "set the video format");
		check(transform->SetInputType(input, videoType(MFVideoFormat_NV12, width, height).Get(), 0), "set the picture format");

		if (isHardware) {
			ComPtr<IMFMediaEventGenerator> source;
			check(transform.As(&source), "listen to the video encoder");
			adopt(events, new EncoderEvents(source));
		}
		check(transform->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0), "start the video encoder");
		check(transform->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0), "start the video encoder");
	}

	// Without all of this, an encoder can keep its memory on the graphics chip.
	~Encoder() {
		transform->ProcessMessage(MFT_MESSAGE_NOTIFY_END_OF_STREAM, 0);
		transform->ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
		transform->ProcessMessage(MFT_MESSAGE_NOTIFY_END_STREAMING, 0);
		if (events) transform->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, 0);
		ComPtr<IMFShutdown> shutdown;
		if (SUCCEEDED(transform.As(&shutdown))) shutdown->Shutdown();
		if (events) events->stop();
		source->ShutdownObject();
	}

	// Returns false if the encoder is stuck.
	bool handIn(IMFSample *picture, bool keyframe, const Compressing &about) {
		if (events && !events->waitForInput()) return false;
		const Lock now(lock);
		if (keyframe) set(CODECAPI_AVEncVideoForceKeyFrame, 1u);
		compressing.push_back(about);
		check(transform->ProcessInput(input, picture, 0), "compress a picture");
		return true;
	}

	// Waits a moment for the next compressed picture.
	ScreenResult takeOut(std::vector<uint8_t> &result, Compressing &about) {
		if (events && !events->waitForOutput()) return isStuck() ? SCREEN_LOST : SCREEN_UNCHANGED;
		{
			const Lock now(lock);
			const HRESULT code = compressing.empty() ? MF_E_TRANSFORM_NEED_MORE_INPUT : take(result);
			if (SUCCEEDED(code)) {
				if (compressing.empty()) return SCREEN_LOST;
				about = compressing.front();
				compressing.pop_front();
				return SCREEN_PICTURE;
			}
			if (code == MF_E_TRANSFORM_STREAM_CHANGE) {
				// Some encoders fill in details of the format with the first picture and want to have them confirmed.
				ComPtr<IMFMediaType> type;
				check(transform->GetOutputAvailableType(output, 0, &type), "set the video format");
				check(transform->SetOutputType(output, type.Get(), 0), "set the video format");
				return SCREEN_UNCHANGED;
			}
			if (code != MF_E_TRANSFORM_NEED_MORE_INPUT) check(code, "get a compressed picture");
		}
		if (!events) Sleep(1);  // Windows's own encoder doesn't tell when it is done
		return isStuck() ? SCREEN_LOST : SCREEN_UNCHANGED;
	}

	bool isBusy() {
		const Lock now(lock);
		return !compressing.empty();
	}

	std::vector<uint8_t> header() {
		ComPtr<IMFMediaType> type;
		UINT32 size = 0;
		if (FAILED(transform->GetOutputCurrentType(output, &type)) ||
		    FAILED(type->GetBlobSize(MF_MT_MPEG_SEQUENCE_HEADER, &size))) return {};
		std::vector<uint8_t> bytes(size);
		type->GetBlob(MF_MT_MPEG_SEQUENCE_HEADER, bytes.data(), size, nullptr);
		return bytes;
	}

private:
	static ComPtr<IMFMediaType> videoType(const GUID &format, UINT32 width, UINT32 height) {
		ComPtr<IMFMediaType> type;
		check(MFCreateMediaType(&type), "describe the video");
		type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
		type->SetGUID(MF_MT_SUBTYPE, format);
		type->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
		MFSetAttributeSize(type.Get(), MF_MT_FRAME_SIZE, width, height);
		MFSetAttributeRatio(type.Get(), MF_MT_FRAME_RATE, frameRate, 1);
		MFSetAttributeRatio(type.Get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
		type->SetUINT32(MF_MT_VIDEO_PRIMARIES, MFVideoPrimaries_BT709);
		type->SetUINT32(MF_MT_TRANSFER_FUNCTION, MFVideoTransFunc_709);
		type->SetUINT32(MF_MT_YUV_MATRIX, MFVideoTransferMatrix_BT709);
		type->SetUINT32(MF_MT_VIDEO_NOMINAL_RANGE, MFNominalRange_16_235);
		return type;
	}

	bool isStuck() {
		const Lock now(lock);
		return !compressing.empty() && milliseconds() - compressing.front().since > encoderPatience;
	}

	void set(const GUID &option, bool value) {
		VARIANT v = {};
		v.vt = VT_BOOL;
		v.boolVal = value ? VARIANT_TRUE : VARIANT_FALSE;
		if (options) options->SetValue(&option, &v);
	}

	void set(const GUID &option, UINT32 value) {
		VARIANT v = {};
		v.vt = VT_UI4;
		v.ulVal = value;
		if (options) options->SetValue(&option, &v);
	}

	HRESULT take(std::vector<uint8_t> &result) {
		MFT_OUTPUT_STREAM_INFO info = {};
		check(transform->GetOutputStreamInfo(output, &info), "get a compressed picture");
		ComPtr<IMFSample> sample;
		if (!(info.dwFlags & (MFT_OUTPUT_STREAM_PROVIDES_SAMPLES | MFT_OUTPUT_STREAM_CAN_PROVIDE_SAMPLES))) {
			ComPtr<IMFMediaBuffer> memory;
			check(MFCreateSample(&sample), "make room for a compressed picture");
			check(MFCreateMemoryBuffer(std::max<DWORD>(info.cbSize, 4 << 20), &memory), "make room for a compressed picture");
			sample->AddBuffer(memory.Get());
		}
		MFT_OUTPUT_DATA_BUFFER slot = {output, sample.Get(), 0, nullptr};
		DWORD status = 0;
		const HRESULT code = transform->ProcessOutput(0, 1, &slot, &status);
		if (slot.pEvents) slot.pEvents->Release();
		if (!sample) adopt(sample, slot.pSample);
		if (FAILED(code)) return code;

		ComPtr<IMFMediaBuffer> buffer;
		BYTE *bytes = nullptr;
		DWORD size = 0;
		check(sample->ConvertToContiguousBuffer(&buffer), "read a compressed picture");
		check(buffer->Lock(&bytes, nullptr, &size), "read a compressed picture");
		result.assign(bytes, bytes + size);
		buffer->Unlock();
		return S_OK;
	}

	const ComPtr<IMFActivate> source;
	const ComPtr<IMFTransform> transform;
	SRWLOCK lock = SRWLOCK_INIT;  // for the encoder and the next one
	std::deque<Compressing> compressing;
	ComPtr<ICodecAPI> options;
	ComPtr<EncoderEvents> events;  // only for a hardware encoder
	DWORD input = 0, output = 0;
};

void prepareProcess() {
	static const bool once = [] {
		// Without this, Windows gives scaled positions on a display with large text.
		SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
		CO_MTA_USAGE_COOKIE all;
		CoIncrementMTAUsage(&all);  // for every thread that doesn't ask for something else
		MFStartup(MF_VERSION, MFSTARTUP_LITE);
		// Windows slows down programs whose window is hidden. Windows 11 also makes their short waits longer,
		// among them those inside a video encoder. Windows 10 doesn't know the second part.
		constexpr ULONG timerResolution = 4;  // PROCESS_POWER_THROTTLING_IGNORE_TIMER_RESOLUTION
		PROCESS_POWER_THROTTLING_STATE power = {PROCESS_POWER_THROTTLING_CURRENT_VERSION, PROCESS_POWER_THROTTLING_EXECUTION_SPEED | timerResolution, 0};
		if (!SetProcessInformation(GetCurrentProcess(), ProcessPowerThrottling, &power, sizeof power)) {
			power.ControlMask = PROCESS_POWER_THROTTLING_EXECUTION_SPEED;
			SetProcessInformation(GetCurrentProcess(), ProcessPowerThrottling, &power, sizeof power);
		}
		return true;
	}();
	(void)once;
}

}  // namespace

struct Screen {
	explicit Screen(const ScreenOptions &options) {
		openDisplay(options.extended != 0);
		chooseSize(options);
		prepareConversion();
		chooseEncoder(options);
		// A precise clock, because Sleep can take 16 ms instead of 1.
		clock = CreateWaitableTimerExW(nullptr, nullptr, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS);
	}

	~Screen() {
		encoder.reset();
		duplication.Reset();
		if (clock) CloseHandle(clock);
		// The graphics chip frees memory only once it has nothing left to do with it.
		if (context) {
			context->ClearState();
			context->Flush();
		}
	}

	ScreenResult capture(ScreenWant want) {
		const HRESULT code = waitForChange(want);
		if (FAILED(code) && code != DXGI_ERROR_WAIT_TIMEOUT) return SCREEN_LOST;
		const double now = milliseconds();
		// A mouse can move a thousand times a second. Its moves wait a little, so that
		// they go along with the next change of the picture or with each other.
		if (pointerMovedAt != 0 && now - pointerMovedAt >= pointerWait) isNew = true;
		if (!hasPicture || (!isNew && want == WANT_CHANGE)) return SCREEN_UNCHANGED;
		pointerMovedAt = 0;
		isNew = false;

		const bool withPointer = drawPointer();
		Target &target = targets[nextTarget++ % std::size(targets)];
		convert(target, withPointer ? drawnView.Get() : desktopView.Get(), now);
		const Compressing about = {now, changes};
		changes = 0;
		return encoder->handIn(target.sample.Get(), want == WANT_KEYFRAME, about) ? SCREEN_PICTURE : SCREEN_LOST;
	}

	ScreenResult next(ScreenPicture &picture) {
		Compressing about = {};
		const ScreenResult result = encoder->takeOut(output, about);
		if (result == SCREEN_PICTURE) {
			picture = {output.data(), int(output.size()), header.data(), int(header.size()), milliseconds() - about.since, about.changes};
		}
		return result;
	}

	RECT area = {};  // of the display, on the desktop
	UINT32 width = 0, height = 0;  // of the video
	bool isHEVC = false;

private:
	struct Target {
		ComPtr<ID3D11VideoProcessorOutputView> view;
		ComPtr<IMFSample> sample;
	};

	// Copies the newest picture, if there is one within a moment.
	HRESULT waitForChange(ScreenWant want) {
		const double start = milliseconds();
		for (;;) {
			// Waiting inside Windows could hold up the encoder, which uses the same connection
			// to the graphics chip. So that is only for when it has nothing to do.
			const bool isBusy = encoder->isBusy();
			DWORD patience = 0;
			if (!hasPicture || (want == WANT_CHANGE && !isBusy)) patience = pointerMovedAt != 0 ? DWORD(pointerWait) : moment;
			DXGI_OUTDUPL_FRAME_INFO change = {};
			ComPtr<IDXGIResource> resource;
			const HRESULT code = duplication->AcquireNextFrame(patience, &change, &resource);
			if (SUCCEEDED(code)) {
				if (change.LastPresentTime.QuadPart != 0) {
					ComPtr<ID3D11Texture2D> newest;
					check(resource.As(&newest), "read the screen");
					context->CopyResource(desktop.Get(), newest.Get());
					hasPicture = isNew = true;
					changes += int(change.AccumulatedFrames);
				} else if (pointerMovedAt == 0) {
					pointerMovedAt = milliseconds();
				}
				duplication->ReleaseFrame();
				return code;
			}
			if (code != DXGI_ERROR_WAIT_TIMEOUT || want != WANT_CHANGE || patience != 0) return code;
			const double now = milliseconds();
			if (now - start > moment || (pointerMovedAt != 0 && now - pointerMovedAt >= pointerWait)) return code;
			LARGE_INTEGER soon;
			soon.QuadPart = -5'000;  // half a millisecond
			if (clock && SetWaitableTimer(clock, &soon, 0, nullptr, nullptr, FALSE)) WaitForSingleObject(clock, moment);
			else Sleep(1);
		}
	}

	void openDisplay(bool extended) {
		ComPtr<IDXGIFactory1> factory;
		check(CreateDXGIFactory1(IID_PPV_ARGS(&factory)), "reach the graphics chip");
		ComPtr<IDXGIAdapter1> adapter;
		ComPtr<IDXGIOutput> display;
		for (UINT a = 0; !display && factory->EnumAdapters1(a, adapter.ReleaseAndGetAddressOf()) == S_OK; a++) {
			ComPtr<IDXGIOutput> candidate;
			for (UINT d = 0; !display && adapter->EnumOutputs(d, candidate.ReleaseAndGetAddressOf()) == S_OK; d++) {
				DXGI_OUTPUT_DESC about;
				candidate->GetDesc(&about);
				// The main display is the one where the desktop's positions start.
				const bool isMain = about.DesktopCoordinates.left == 0 && about.DesktopCoordinates.top == 0;
				if (about.AttachedToDesktop && (extended ? !isMain && isVirtualDisplay(about.DeviceName) : isMain)) {
					area = about.DesktopCoordinates;
					display = candidate;
				}
			}
			if (display) break;
		}
		if (!display) throw Failure{extended ? "find the extra display" : "find the main display", DXGI_ERROR_NOT_FOUND};

		// The encoder has to be on the chip that the display is connected to.
		check(D3D11CreateDevice(adapter.Get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr,
		                        D3D11_CREATE_DEVICE_BGRA_SUPPORT | D3D11_CREATE_DEVICE_VIDEO_SUPPORT, nullptr, 0,
		                        D3D11_SDK_VERSION, &device, nullptr, &context),
		      "use the graphics chip");
		ComPtr<ID3D10Multithread> threads;
		if (SUCCEEDED(device.As(&threads))) threads->SetMultithreadProtected(TRUE);

		// These small jobs should not have to wait behind a game or a video. Windows may refuse.
		ComPtr<IDXGIDevice> urgent;
		if (SUCCEEDED(device.As(&urgent))) urgent->SetGPUThreadPriority(7);

		ComPtr<IDXGIOutput1> source;
		check(display.As(&source), "take pictures of the screen");
		check(source->DuplicateOutput(device.Get(), &duplication), "take pictures of the screen");
		DXGI_OUTDUPL_DESC about;
		duplication->GetDesc(&about);
		if (about.Rotation != DXGI_MODE_ROTATION_IDENTITY && about.Rotation != DXGI_MODE_ROTATION_UNSPECIFIED) {
			throw Failure{"show a display that is turned", E_NOTIMPL};
		}
	}

	void chooseSize(const ScreenOptions &options) {
		// The iPad can be held either way, so the long side is compared with the long side.
		const double w = area.right - area.left, h = area.bottom - area.top;
		const double ratio = options.scale * std::min({1.0, std::max(options.device_width, options.device_height) / std::max(w, h),
		                                               std::min(options.device_width, options.device_height) / std::min(w, h)});
		const auto even = [&](double side) { return static_cast<UINT32>(std::max(1L, std::lround(side * ratio / 2)) * 2); };
		width = even(w);
		height = even(h);
	}

	ComPtr<ID3D11Texture2D> texture(DXGI_FORMAT format, UINT w, UINT h, UINT use, UINT extra = 0) {
		const CD3D11_TEXTURE2D_DESC about(format, w, h, 1, 1, use, D3D11_USAGE_DEFAULT, 0, 1, 0, extra);
		ComPtr<ID3D11Texture2D> result;
		check(device->CreateTexture2D(&about, nullptr, &result), "make room for a picture");
		return result;
	}

	void prepareConversion() {
		const UINT w = area.right - area.left, h = area.bottom - area.top;
		desktop = texture(DXGI_FORMAT_B8G8R8A8_UNORM, w, h, D3D11_BIND_RENDER_TARGET);
		drawn = texture(DXGI_FORMAT_B8G8R8A8_UNORM, w, h, D3D11_BIND_RENDER_TARGET);
		patchWidth = std::min(LONG(w), pointerSize);
		patchHeight = std::min(LONG(h), pointerSize);
		patch = texture(DXGI_FORMAT_B8G8R8A8_UNORM, patchWidth, patchHeight, D3D11_BIND_RENDER_TARGET, D3D11_RESOURCE_MISC_GDI_COMPATIBLE);

		ComPtr<ID3D11VideoDevice> videoDevice;
		check(device.As(&videoDevice), "use the video hardware");
		check(context.As(&video), "use the video hardware");
		D3D11_VIDEO_PROCESSOR_CONTENT_DESC about = {};
		about.InputFrameFormat = D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE;
		about.InputFrameRate = about.OutputFrameRate = {frameRate, 1};
		about.InputWidth = w;
		about.InputHeight = h;
		about.OutputWidth = width;
		about.OutputHeight = height;
		about.Usage = D3D11_VIDEO_USAGE_PLAYBACK_NORMAL;
		ComPtr<ID3D11VideoProcessorEnumerator> kinds;
		check(videoDevice->CreateVideoProcessorEnumerator(&about, &kinds), "convert pictures");
		check(videoDevice->CreateVideoProcessor(kinds.Get(), 0, &converter), "convert pictures");
		video->VideoProcessorSetStreamFrameFormat(converter.Get(), 0, D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE);
		video->VideoProcessorSetStreamAutoProcessingMode(converter.Get(), 0, FALSE);  // no "improved" colors
		ComPtr<ID3D11VideoContext1> colors;
		check(context.As(&colors), "convert pictures");
		colors->VideoProcessorSetStreamColorSpace1(converter.Get(), 0, DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709);
		colors->VideoProcessorSetOutputColorSpace1(converter.Get(), DXGI_COLOR_SPACE_YCBCR_STUDIO_G22_LEFT_P709);

		D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC from = {};
		from.ViewDimension = D3D11_VPIV_DIMENSION_TEXTURE2D;
		check(videoDevice->CreateVideoProcessorInputView(desktop.Get(), kinds.Get(), &from, &desktopView), "convert pictures");
		check(videoDevice->CreateVideoProcessorInputView(drawn.Get(), kinds.Get(), &from, &drawnView), "convert pictures");
		D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC to = {};
		to.ViewDimension = D3D11_VPOV_DIMENSION_TEXTURE2D;
		for (Target &target : targets) {
			const ComPtr<ID3D11Texture2D> picture = texture(DXGI_FORMAT_NV12, width, height, D3D11_BIND_RENDER_TARGET);
			check(videoDevice->CreateVideoProcessorOutputView(picture.Get(), kinds.Get(), &to, &target.view), "convert pictures");
			ComPtr<IMFMediaBuffer> buffer;
			ComPtr<IMF2DBuffer> layout;
			DWORD size = 0;
			check(MFCreateDXGISurfaceBuffer(IID_ID3D11Texture2D, picture.Get(), 0, FALSE, &buffer), "make room for a picture");
			check(buffer.As(&layout), "make room for a picture");
			check(layout->GetContiguousLength(&size), "make room for a picture");
			buffer->SetCurrentLength(size);
			check(MFCreateSample(&target.sample), "make room for a picture");
			target.sample->AddBuffer(buffer.Get());
			target.sample->SetSampleDuration(10'000'000 / frameRate);
		}
	}

	void chooseEncoder(const ScreenOptions &options) {
		UINT token = 0;
		check(MFCreateDXGIDeviceManager(&token, &manager), "use the video hardware");
		check(manager->ResetDevice(device.Get(), token), "use the video hardware");
		const struct { GUID format; UINT32 kind; } choices[] = {
		    {MFVideoFormat_HEVC, MFT_ENUM_FLAG_HARDWARE},
		    {MFVideoFormat_H264, MFT_ENUM_FLAG_HARDWARE},
		    {MFVideoFormat_H264, MFT_ENUM_FLAG_SYNCMFT},  // Windows's own, without hardware
		};
		Failure last = {"find a video encoder", MF_E_NOT_FOUND};
		for (const auto &choice : choices) {
			const MFT_REGISTER_TYPE_INFO from = {MFMediaType_Video, MFVideoFormat_NV12}, to = {MFMediaType_Video, choice.format};
			IMFActivate **found = nullptr;
			UINT32 count = 0;
			if (FAILED(MFTEnumEx(MFT_CATEGORY_VIDEO_ENCODER, choice.kind | MFT_ENUM_FLAG_SORTANDFILTER, &from, &to, &found, &count))) continue;
			for (UINT32 i = 0; i < count; i++) {
				ComPtr<IMFActivate> candidate;
				adopt(candidate, found[i]);
				if (encoder) continue;
				WCHAR name[100] = L"an encoder without a name";
				candidate->GetString(MFT_FRIENDLY_NAME_Attribute, name, UINT32(std::size(name)), nullptr);
				char line[300];
				snprintf(line, sizeof line, "%ls (%s): ", name, choice.format == MFVideoFormat_HEVC ? "HEVC" : "H.264");
				tried += line;
				try {
					ComPtr<IMFTransform> transform;
					check(candidate->ActivateObject(IID_PPV_ARGS(&transform)), "open the video encoder");
					encoder = std::make_unique<Encoder>(candidate, transform, manager.Get(), choice.format, width, height,
					                                    options.bits_per_second, options.fast != 0);
					// A first picture shows whether it really works. A laptop can have
					// encoders on a graphics chip that isn't connected to its screen.
					targets[0].sample->SetSampleTime(0);
					ScreenResult result = SCREEN_LOST;
					if (encoder->handIn(targets[0].sample.Get(), true, {milliseconds(), 0})) {
						Compressing about;
						do result = encoder->takeOut(output, about);
						while (result == SCREEN_UNCHANGED);
					}
					if (result != SCREEN_PICTURE) encoder.reset();
					tried += encoder ? "works\n" : "no picture came out\n";
				} catch (const Failure &failure) {
					last = failure;
					encoder.reset();
					snprintf(line, sizeof line, "can't %s (%08lX)\n", failure.step, static_cast<unsigned long>(failure.code));
					tried += line;
				}
			}
			CoTaskMemFree(found);
			if (encoder) {
				isHEVC = choice.format == MFVideoFormat_HEVC;
				header = encoder->header();
				return;
			}
		}
		throw last;
	}

	// Makes a copy of the picture with the mouse pointer on it. Returns false if the pointer
	// is hidden or on another display. Only the part around it goes through GDI, because
	// the graphics chip has to stop and hand that part over each time.
	bool drawPointer() {
		CURSORINFO pointer = {};
		pointer.cbSize = sizeof pointer;
		// Windows hides the pointer itself while fingers are used.
		if (!GetCursorInfo(&pointer) || pointer.flags != CURSOR_SHOWING) return false;
		ICONINFO shape = {};
		if (!GetIconInfo(pointer.hCursor, &shape)) return false;
		BITMAP size = {};
		GetObjectW(shape.hbmMask, sizeof size, &size);
		if (!shape.hbmColor) size.bmHeight /= 2;  // then the mask holds two pictures, one above the other
		if (shape.hbmMask) DeleteObject(shape.hbmMask);
		if (shape.hbmColor) DeleteObject(shape.hbmColor);
		const LONG w = area.right - area.left, h = area.bottom - area.top;
		const LONG x = pointer.ptScreenPos.x - area.left - LONG(shape.xHotspot), y = pointer.ptScreenPos.y - area.top - LONG(shape.yHotspot);
		if (x >= w || y >= h || x + size.bmWidth <= 0 || y + size.bmHeight <= 0) return false;

		const LONG left = std::clamp(x, 0L, w - patchWidth), top = std::clamp(y, 0L, h - patchHeight);
		const D3D11_BOX around = {UINT(left), UINT(top), 0, UINT(left + patchWidth), UINT(top + patchHeight), 1};
		context->CopySubresourceRegion(patch.Get(), 0, 0, 0, 0, desktop.Get(), 0, &around);
		ComPtr<IDXGISurface1> surface;
		HDC canvas = nullptr;
		if (FAILED(patch.As(&surface)) || FAILED(surface->GetDC(FALSE, &canvas))) return false;
		DrawIconEx(canvas, x - left, y - top, pointer.hCursor, 0, 0, 0, nullptr, DI_NORMAL);
		surface->ReleaseDC(nullptr);
		context->CopyResource(drawn.Get(), desktop.Get());
		context->CopySubresourceRegion(drawn.Get(), 0, UINT(left), UINT(top), 0, patch.Get(), 0, nullptr);
		return true;
	}

	void convert(Target &target, ID3D11VideoProcessorInputView *picture, double now) {
		D3D11_VIDEO_PROCESSOR_STREAM stream = {};
		stream.Enable = TRUE;
		stream.pInputSurface = picture;
		check(video->VideoProcessorBlt(converter.Get(), target.view.Get(), 0, 1, &stream), "convert a picture");
		if (startedAt == 0) startedAt = now - 1000.0 / frameRate;
		target.sample->SetSampleTime(static_cast<LONGLONG>((now - startedAt) * 10'000));
	}

	ComPtr<ID3D11Device> device;
	ComPtr<ID3D11DeviceContext> context;
	ComPtr<IDXGIOutputDuplication> duplication;
	ComPtr<ID3D11Texture2D> desktop, drawn;  // the newest picture, and the same with the mouse pointer on it
	ComPtr<ID3D11Texture2D> patch;           // the part around the pointer
	LONG patchWidth = 0, patchHeight = 0;
	ComPtr<ID3D11VideoContext> video;
	ComPtr<ID3D11VideoProcessor> converter;
	ComPtr<ID3D11VideoProcessorInputView> desktopView, drawnView;
	ComPtr<IMFDXGIDeviceManager> manager;
	Target targets[4];  // more than can be in the encoder
	std::unique_ptr<Encoder> encoder;
	std::vector<uint8_t> output, header;
	unsigned nextTarget = 0;
	bool hasPicture = false, isNew = false;
	int changes = 0;  // since the last picture that went to the encoder
	HANDLE clock = nullptr;
	static constexpr double pointerWait = 1000.0 / frameRate / 2;
	double pointerMovedAt = 0, startedAt = 0;
};

Screen *screen_open(const ScreenOptions *options, ScreenInfo *info, char *problem, int problemSize) {
	prepareProcess();
	tried.clear();
	try {
		auto screen = std::make_unique<Screen>(*options);
		const RECT &area = screen->area;
		*info = {int(area.left), int(area.top), int(area.right - area.left), int(area.bottom - area.top),
		         int(screen->width), int(screen->height), screen->isHEVC};
		return screen.release();
	} catch (const Failure &failure) {
		snprintf(problem, problemSize, "%s (Windows says %08lX)", failure.step, static_cast<unsigned long>(failure.code));
		return nullptr;
	}
}

ScreenResult screen_capture(Screen *screen, ScreenWant want) {
	try {
		return screen->capture(want);
	} catch (const Failure &) {
		return SCREEN_LOST;
	}
}

ScreenResult screen_next(Screen *screen, ScreenPicture *picture) {
	try {
		return screen->next(*picture);
	} catch (const Failure &) {
		return SCREEN_LOST;
	}
}

void screen_close(Screen *screen) { delete screen; }

const char *screen_tried(void) { return tried.c_str(); }
