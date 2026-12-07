#include "wic_heic_decoder.h"

#include <windows.h>
#include <wincodec.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>

namespace wic_heic {
namespace {

template <typename T>
class ComRef {
 public:
  ComRef() = default;
  ~ComRef() { Reset(); }
  ComRef(const ComRef&) = delete;
  ComRef& operator=(const ComRef&) = delete;

  T** Put() {
    Reset();
    return &ptr_;
  }
  T* Get() const { return ptr_; }
  T* operator->() const { return ptr_; }

  void Reset() {
    if (ptr_ != nullptr) {
      ptr_->Release();
      ptr_ = nullptr;
    }
  }

 private:
  T* ptr_ = nullptr;
};

// Workers reach this code from one dedicated thread, but the apartment is
// still claimed explicitly so the call does not depend on the caller.
class ScopedCom {
 public:
  ScopedCom() : hr_(::CoInitializeEx(nullptr, COINIT_MULTITHREADED)) {}
  ~ScopedCom() {
    if (SUCCEEDED(hr_)) ::CoUninitialize();
  }
  ScopedCom(const ScopedCom&) = delete;
  ScopedCom& operator=(const ScopedCom&) = delete;

  // RPC_E_CHANGED_MODE means the thread already joined an apartment; decoding
  // still works and this scope must not uninitialise somebody else's COM.
  bool usable() const { return SUCCEEDED(hr_) || hr_ == RPC_E_CHANGED_MODE; }

 private:
  HRESULT hr_;
};

bool IsMissingCodec(HRESULT hr) {
  return hr == WINCODEC_ERR_COMPONENTNOTFOUND ||
         hr == WINCODEC_ERR_COMPONENTINITIALIZEFAILURE ||
         hr == WINCODEC_ERR_UNKNOWNIMAGEFORMAT ||
         hr == WINCODEC_ERR_UNSUPPORTEDVERSION ||
         hr == REGDB_E_CLASSNOTREG || hr == E_NOINTERFACE;
}

// Missing HEVC support surfaces from the frame decoder rather than at
// decoder creation.
bool IsMissingVideoCodec(HRESULT hr) {
  return hr == WINCODEC_ERR_COMPONENTNOTFOUND ||
         hr == WINCODEC_ERR_UNSUPPORTEDOPERATION ||
         hr == WINCODEC_ERR_UNSUPPORTEDPIXELFORMAT ||
         hr == WINCODEC_ERR_VALUEOUTOFRANGE || hr == E_NOINTERFACE ||
         hr == HRESULT_FROM_WIN32(ERROR_NOT_FOUND);
}

uint32_t ReadBigEndian32(const uint8_t* p) {
  return (static_cast<uint32_t>(p[0]) << 24) |
         (static_cast<uint32_t>(p[1]) << 16) |
         (static_cast<uint32_t>(p[2]) << 8) | static_cast<uint32_t>(p[3]);
}

bool BrandEquals(const uint8_t* p, const char* brand) {
  return std::memcmp(p, brand, 4) == 0;
}

// HEVC-coded HEIF still images: `heic`/`hevc` plus their sequence variants.
bool IsHevcHeifBrand(const uint8_t* brand) {
  return BrandEquals(brand, "heic") || BrandEquals(brand, "heix") ||
         BrandEquals(brand, "heim") || BrandEquals(brand, "heis") ||
         BrandEquals(brand, "hevc") || BrandEquals(brand, "hevx") ||
         BrandEquals(brand, "hevm") || BrandEquals(brand, "hevs");
}

bool IsAvifBrand(const uint8_t* brand) {
  return BrandEquals(brand, "avif") || BrandEquals(brand, "avis");
}

bool IsGenericHeifBrand(const uint8_t* brand) {
  return BrandEquals(brand, "mif1") || BrandEquals(brand, "mif2") ||
         BrandEquals(brand, "msf1");
}

uint32_t FitDimension(uint32_t maxDimension, uint32_t fallback) {
  const uint32_t requested = maxDimension == 0 ? fallback : maxDimension;
  return std::min(requested, kMaxSidePixels);
}

}  // namespace

bool LooksLikeHeif(const uint8_t* data, size_t size) {
  if (data == nullptr || size < 16) return false;
  if (!BrandEquals(data + 4, "ftyp")) return false;

  // Only the ftyp box is inspected. A zero or one box size means "to end of
  // file" / 64-bit size, neither of which appears in the stills the CDN
  // serves, so those are rejected instead of scanning the whole payload.
  const uint32_t box_size = ReadBigEndian32(data);
  if (box_size < 16 || box_size > size) return false;
  const size_t end = box_size;

  if (IsAvifBrand(data + 8)) return false;
  if (IsHevcHeifBrand(data + 8)) return true;
  // A generic HEIF container only counts when a compatible brand names HEVC.
  if (!IsGenericHeifBrand(data + 8)) return false;

  for (size_t offset = 16; offset + 4 <= end; offset += 4) {
    if (IsHevcHeifBrand(data + offset)) return true;
  }
  return false;
}

Status EncodeFirstFramePng(const uint8_t* data, size_t size,
                           uint32_t max_width, uint32_t max_height,
                           std::vector<uint8_t>* png) {
  if (data == nullptr || png == nullptr || size < 16) {
    return Status::kInvalidArguments;
  }
  if (size > kMaxEncodedBytes) return Status::kTooLarge;
  if (!LooksLikeHeif(data, size)) return Status::kUnsupported;

  ScopedCom com;
  if (!com.usable()) return Status::kDecodeFailed;

  ComRef<IWICImagingFactory> factory;
  HRESULT hr = ::CoCreateInstance(
      CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
      IID_IWICImagingFactory, reinterpret_cast<void**>(factory.Put()));
  if (FAILED(hr)) return Status::kDecodeFailed;

  ComRef<IWICStream> stream;
  hr = factory->CreateStream(stream.Put());
  if (FAILED(hr)) return Status::kDecodeFailed;
  hr = stream->InitializeFromMemory(const_cast<BYTE*>(data),
                                    static_cast<DWORD>(size));
  if (FAILED(hr)) return Status::kInvalidArguments;

  ComRef<IWICBitmapDecoder> decoder;
  hr = factory->CreateDecoderFromStream(stream.Get(), nullptr,
                                        WICDecodeMetadataCacheOnDemand,
                                        decoder.Put());
  if (FAILED(hr)) {
    return IsMissingCodec(hr) ? Status::kUnsupported : Status::kDecodeFailed;
  }

  UINT frame_count = 0;
  if (FAILED(decoder->GetFrameCount(&frame_count)) || frame_count == 0) {
    return Status::kDecodeFailed;
  }

  ComRef<IWICBitmapFrameDecode> frame;
  if (FAILED(decoder->GetFrame(0, frame.Put()))) {
    return IsMissingVideoCodec(hr) ? Status::kUnsupported : Status::kDecodeFailed;
  }

  UINT source_width = 0;
  UINT source_height = 0;
  hr = frame->GetSize(&source_width, &source_height);
  if (FAILED(hr) || source_width == 0 || source_height == 0) {
    return Status::kUnsupported;
  }
  // Reject absurd dimensions before asking WIC to decode the frame: the header
  // alone can declare hundreds of megapixels.
  if (static_cast<uint64_t>(source_width) * source_height > kMaxSourcePixels) {
    return Status::kTooLarge;
  }

  const uint32_t limit_width = FitDimension(max_width, 2048u);
  const uint32_t limit_height = FitDimension(max_height, 4096u);

  double scale = 1.0;
  if (source_width > limit_width) {
    scale = std::min(scale, static_cast<double>(limit_width) / source_width);
  }
  if (source_height > limit_height) {
    scale = std::min(scale, static_cast<double>(limit_height) / source_height);
  }
  // The pixel budget can bind before either side does, so fold it into the
  // same ratio instead of shaving one side pixel by pixel (which would drift
  // the aspect ratio).
  const double pixels = static_cast<double>(source_width) * source_height;
  if (pixels * scale * scale > static_cast<double>(kMaxPixels)) {
    scale = std::sqrt(static_cast<double>(kMaxPixels) / pixels);
  }
  uint32_t width = static_cast<uint32_t>(
      std::max(1.0, static_cast<double>(source_width) * scale));
  uint32_t height = static_cast<uint32_t>(
      std::max(1.0, static_cast<double>(source_height) * scale));
  // Rounding can still land one pixel over the budget; step the longer side.
  if (static_cast<uint64_t>(width) * height > kMaxPixels) {
    if (width >= height) {
      width = static_cast<uint32_t>(kMaxPixels / height);
    } else {
      height = static_cast<uint32_t>(kMaxPixels / width);
    }
    width = std::max(1u, width);
    height = std::max(1u, height);
  }

  // Scale through WIC rather than materialising the native bitmap first.
  IWICBitmapSource* scaled = nullptr;
  ComRef<IWICBitmapScaler> scaler;
  if (width == source_width && height == source_height) {
    frame->AddRef();
    scaled = frame.Get();
  } else {
    hr = factory->CreateBitmapScaler(scaler.Put());
    if (FAILED(hr)) return Status::kDecodeFailed;
    hr = scaler->Initialize(frame.Get(), width, height,
                            WICBitmapInterpolationModeFant);
    if (FAILED(hr)) {
      return IsMissingVideoCodec(hr) ? Status::kUnsupported
                                     : Status::kDecodeFailed;
    }
    scaler->AddRef();
    scaled = scaler.Get();
  }
  ComRef<IWICBitmapSource> source;
  *source.Put() = scaled;

  // Convert to the premultiplied 32bpp BGRA that PNG encoders prefer. Doing the
  // conversion here keeps alpha handling entirely inside WIC.
  ComRef<IWICFormatConverter> converter;
  hr = factory->CreateFormatConverter(converter.Put());
  if (FAILED(hr)) return Status::kDecodeFailed;
  hr = converter->Initialize(source.Get(), GUID_WICPixelFormat32bppPBGRA,
                             WICBitmapDitherTypeNone, nullptr, 0.0,
                             WICBitmapPaletteTypeCustom);
  if (FAILED(hr)) {
    return IsMissingVideoCodec(hr) ? Status::kUnsupported
                                   : Status::kDecodeFailed;
  }

  ComRef<IStream> mem;
  if (FAILED(::CreateStreamOnHGlobal(nullptr, TRUE, mem.Put()))) {
    return Status::kDecodeFailed;
  }

  ComRef<IWICBitmapEncoder> encoder;
  hr = factory->CreateEncoder(GUID_ContainerFormatPng, nullptr, encoder.Put());
  if (FAILED(hr)) return Status::kDecodeFailed;
  hr = encoder->Initialize(mem.Get(), WICBitmapEncoderNoCache);
  if (FAILED(hr)) return Status::kDecodeFailed;

  ComRef<IWICBitmapFrameEncode> frame_encode;
  ComRef<IPropertyBag2> options;
  hr = encoder->CreateNewFrame(frame_encode.Put(), options.Put());
  if (FAILED(hr)) return Status::kDecodeFailed;
  hr = frame_encode->Initialize(options.Get());
  if (FAILED(hr)) return Status::kDecodeFailed;

  hr = frame_encode->SetSize(width, height);
  if (FAILED(hr)) return Status::kDecodeFailed;
  WICPixelFormatGUID format = GUID_WICPixelFormat32bppPBGRA;
  hr = frame_encode->SetPixelFormat(&format);
  if (FAILED(hr)) return Status::kDecodeFailed;
  hr = frame_encode->WriteSource(converter.Get(), nullptr);
  if (FAILED(hr)) {
    return IsMissingVideoCodec(hr) ? Status::kUnsupported
                                   : Status::kDecodeFailed;
  }
  if (FAILED(frame_encode->Commit()) || FAILED(encoder->Commit())) {
    return Status::kDecodeFailed;
  }

  HGLOBAL handle = nullptr;
  if (FAILED(::GetHGlobalFromStream(mem.Get(), &handle)) || handle == nullptr) {
    return Status::kDecodeFailed;
  }
  const SIZE_T length = ::GlobalSize(handle);
  const void* bytes = ::GlobalLock(handle);
  if (bytes == nullptr || length == 0) {
    if (bytes != nullptr) ::GlobalUnlock(handle);
    return Status::kDecodeFailed;
  }
  if (length > kMaxPngBytes) {
    ::GlobalUnlock(handle);
    return Status::kTooLarge;
  }
  png->resize(length);
  std::memcpy(png->data(), bytes, length);
  ::GlobalUnlock(handle);
  return Status::kOk;
}

}  // namespace wic_heic
