#include <windows.h>
#include <audiopolicy.h>
#include <endpointvolume.h>
#include <mmdeviceapi.h>
#include <wrl/client.h>

#include <initguid.h>
#include <functiondiscoverykeys_devpkey.h>

#include <iomanip>
#include <sstream>
#include <string>
#include <vector>

namespace {
using Microsoft::WRL::ComPtr;

// Use the driver description, not the user-assigned name or endpoint GUID.
std::wstring DeviceDescription(IMMDevice* device) {
  ComPtr<IPropertyStore> store;
  PROPVARIANT value{};
  std::wstring name = L"unknown";
  if (SUCCEEDED(device->OpenPropertyStore(STGM_READ, &store)) &&
      SUCCEEDED(store->GetValue(PKEY_Device_DeviceDesc, &value)) &&
      value.vt == VT_LPWSTR && value.pwszVal) {
    name.assign(value.pwszVal, wcsnlen(value.pwszVal, 80));
    for (auto& ch : name) {
      if (ch < 32 || ch == L'"') ch = L' ';
    }
  }
  PropVariantClear(&value);
  return name;
}

struct Session {
  ComPtr<IAudioMeterInformation> meter;
  std::wstring levels;
  float peak = -1;
};

std::wstring Levels(IMMDevice* device, IAudioSessionControl2* control) {
  std::wostringstream out;
  out << std::fixed << std::setprecision(1);
  ComPtr<IAudioEndpointVolume> endpoint;
  ComPtr<ISimpleAudioVolume> session;
  device->Activate(__uuidof(IAudioEndpointVolume), CLSCTX_ALL, nullptr,
                   reinterpret_cast<void**>(endpoint.GetAddressOf()));
  control->QueryInterface(IID_PPV_ARGS(&session));
  float level;
  BOOL muted;
  out << L"device=\"" << DeviceDescription(device) << L"\" master=";
  if (endpoint && SUCCEEDED(endpoint->GetMasterVolumeLevelScalar(&level)))
    out << level * 100 << L"%";
  else
    out << L"?";
  out << L" masterMute=";
  if (endpoint && SUCCEEDED(endpoint->GetMute(&muted))) out << muted;
  else out << L"?";
  // ISimpleAudioVolume exposes a linear gain, not the mixer slider curve.
  out << L" sessionGain=" << std::setprecision(5);
  if (session && SUCCEEDED(session->GetMasterVolume(&level))) out << level;
  else out << L"?";
  out << L" sessionMute=";
  if (session && SUCCEEDED(session->GetMute(&muted))) out << muted;
  else out << L"?";
  return out.str();
}

HRESULT FindSessions(IMMDevice* device, std::vector<Session>& found) {
  ComPtr<IAudioSessionManager2> manager;
  HRESULT hr = device->Activate(__uuidof(IAudioSessionManager2), CLSCTX_ALL,
      nullptr, reinterpret_cast<void**>(manager.GetAddressOf()));
  if (FAILED(hr)) return hr;
  ComPtr<IAudioSessionEnumerator> sessions;
  hr = manager->GetSessionEnumerator(&sessions);
  if (FAILED(hr)) return hr;
  int count = 0;
  hr = sessions->GetCount(&count);
  if (FAILED(hr)) return hr;
  for (int i = 0; i < count; ++i) {
    ComPtr<IAudioSessionControl> base;
    ComPtr<IAudioSessionControl2> control;
    AudioSessionState state;
    DWORD pid;
    if (FAILED(sessions->GetSession(i, &base)) || FAILED(base.As(&control)) ||
        control->GetProcessId(&pid) != S_OK || pid != GetCurrentProcessId() ||
        FAILED(control->GetState(&state)) || state != AudioSessionStateActive)
      continue;
    Session item;
    control.As(&item.meter);
    item.levels = Levels(device, control.Get());
    found.push_back(std::move(item));
  }
  return S_OK;
}

HRESULT Snapshot(std::wostringstream& out) {
  ComPtr<IMMDeviceEnumerator> enumerator;
  HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                                CLSCTX_ALL, IID_PPV_ARGS(&enumerator));
  if (FAILED(hr)) return hr;
  // Per-app routing can differ from the default playback endpoint.
  ComPtr<IMMDeviceCollection> devices;
  hr = enumerator->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE, &devices);
  if (FAILED(hr)) return hr;
  UINT count = 0;
  hr = devices->GetCount(&count);
  if (FAILED(hr)) return hr;
  std::vector<Session> found;
  for (UINT i = 0; i < count; ++i) {
    ComPtr<IMMDevice> device;
    hr = devices->Item(i, &device);
    if (SUCCEEDED(hr)) hr = FindSessions(device.Get(), found);
    if (FAILED(hr)) out << L"deviceError=0x" << std::hex
                        << static_cast<DWORD>(hr) << std::dec << L" ";
  }
  out << L"activeSessions=" << found.size();
  if (found.empty()) return S_OK;
  // Meter only. No audio samples are captured. All sessions share one window.
  for (int i = 0; i < 16; ++i) {
    if (i) Sleep(20);
    for (auto& item : found) {
      float peak;
      if (item.meter && SUCCEEDED(item.meter->GetPeakValue(&peak)) &&
          peak > item.peak) item.peak = peak;
    }
  }
  for (const auto& item : found) {
    out << L" [" << item.levels << L" peak=";
    if (item.peak < 0) out << L"?";
    else out << std::fixed << std::setprecision(6) << item.peak;
    out << L"]";
  }
  return S_OK;
}
}  // namespace

// Called synchronously on a Dart worker isolate, never on the platform thread.
extern "C" __declspec(dllexport) HRESULT FqAudioSnapshot(wchar_t* buffer,
                                                        UINT capacity) {
  if (!buffer || !capacity) return E_INVALIDARG;
  const HRESULT init = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  if (FAILED(init) && init != RPC_E_CHANGED_MODE) return init;
  std::wostringstream out;
  const HRESULT hr = Snapshot(out);
  if (SUCCEEDED(init)) CoUninitialize();
  if (FAILED(hr)) return hr;
  return wcsncpy_s(buffer, capacity, out.str().c_str(), _TRUNCATE) == 0
             ? S_OK : HRESULT_FROM_WIN32(ERROR_INSUFFICIENT_BUFFER);
}
