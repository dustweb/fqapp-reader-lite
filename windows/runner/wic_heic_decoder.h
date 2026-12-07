#ifndef RUNNER_WIC_HEIC_DECODER_H_
#define RUNNER_WIC_HEIC_DECODER_H_

#include <cstddef>
#include <cstdint>
#include <vector>

// Decodes HEVC-coded HEIF (.heic) stills through the Windows Imaging Component
// and re-encodes the result as PNG.
//
// WIC ships a HEIF decoder with the "HEIF Image Extensions" that any Windows
// build able to open .heic in Explorer already has. Flutter's Skia codecs have
// no HEIF support, so a chapter illustration served as HEIC could be downloaded
// and cached but never drawn. Returning PNG keeps the hand-off inside the
// engine's normal image decoder: no raw-RGBA ownership or alpha-premultiplication
// rules cross the boundary.
namespace wic_heic {

enum class Status {
  kOk = 0,
  // The payload is missing, empty, or not an HEIF container.
  kInvalidArguments,
  // This system has no HEIF/HEVC decoder (no HEIF Image Extension, or no HEVC
  // video extension), or the container is not HEVC HEIF.
  kUnsupported,
  // The decoder exists but the payload could not be decoded.
  kDecodeFailed,
  // The encoded payload, the source dimensions, or the output exceeds budget.
  kTooLarge,
};

// Hard ceiling on the decoded pixels of one illustration after scaling.
constexpr uint64_t kMaxPixels = 2048ull * 4096ull;

// Ceiling on a single output side, so a bogus request cannot ask WIC for more.
constexpr uint32_t kMaxSidePixels = 16384u;

// Ceiling on the *source* dimensions. A HEIF file can describe a 100-megapixel
// image in a few kilobytes; WIC still has to decode it before scaling, so this
// cap is what actually bounds memory.
constexpr uint64_t kMaxSourcePixels = 64ull * 1024ull * 1024ull;

// Upper bound for the encoded payload accepted from Dart.
constexpr size_t kMaxEncodedBytes = 24u * 1024u * 1024u;

// Upper bound for one PNG handed back to Dart.
constexpr size_t kMaxPngBytes = 64u * 1024u * 1024u;

// Decodes the first frame of |data| and re-encodes it as PNG, scaled down to
// fit |max_width| x |max_height| while preserving the aspect ratio. A value of
// 0 for either means "use the reader default" (2048 / 4096).
//
// |data| must stay valid for the duration of the call.
Status EncodeFirstFramePng(const uint8_t* data, size_t size,
                           uint32_t max_width, uint32_t max_height,
                           std::vector<uint8_t>* png);

// True when |data| starts with an ISO base media file header carrying an HEVC
// HEIF brand, and false for AVIF, MP4 video and unrelated payloads.
bool LooksLikeHeif(const uint8_t* data, size_t size);

}  // namespace wic_heic

#endif  // RUNNER_WIC_HEIC_DECODER_H_
