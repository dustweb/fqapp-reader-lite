#ifndef RUNNER_HEIC_IMAGE_CHANNEL_H_
#define RUNNER_HEIC_IMAGE_CHANNEL_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <condition_variable>
#include <cstdint>
#include <deque>
#include <memory>
#include <mutex>
#include <thread>
#include <vector>

namespace heic_image {

// `fqapp/heic_images` bridge: decodes one HEIC still on a single background
// worker and answers with PNG bytes, which Flutter's normal image decoder reads.
//
// Flutter's Skia codecs have no HEIF support on Windows, so chapter
// illustrations the CDN serves as HEIC could be downloaded but never drawn.
// Only HEVC HEIF payloads reach the decoder; everything else is rejected here
// and stays on the normal Flutter image path.
class Channel {
 public:
  // Worker thread posts this to wake the platform thread, which drains finished
  // replies and answers them there. It carries no payload, so a message that
  // never gets dispatched cannot leak.
  static constexpr UINT kDecodeDoneMessage = WM_APP + 0x51;

  // Decodes waiting for the worker. A chapter can carry a dozen illustrations;
  // beyond this the caller is told to back off instead of queueing unbounded
  // work while a reader pages through the book.
  static constexpr size_t kMaxQueued = 8;

  // |window| receives kDecodeDoneMessage. The caller must call Shutdown()
  // while that window handle is still valid.
  Channel(HWND window, flutter::BinaryMessenger* messenger);
  ~Channel();

  Channel(const Channel&) = delete;
  Channel& operator=(const Channel&) = delete;

  // Answers every outstanding decode — queued, in flight and finished but not
  // yet drained — with a cancellation error, stops the worker and joins it,
  // then detaches the handler. Safe to call more than once.
  void Shutdown();

  // Returns true when |message| was kDecodeDoneMessage and has been consumed.
  bool HandleMessage(UINT message, WPARAM wparam, LPARAM lparam);

 private:
  struct Job;

  void OnDecode(const flutter::MethodCall<flutter::EncodableValue>& call,
                std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                    result);
  void WorkerMain();
  void ReplyToReadyJob();
  void Answer(const std::shared_ptr<Job>& job);
  void Reject(const std::shared_ptr<Job>& job, const char* code,
              const char* message);

  HWND window_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;

  // Guards everything below. |jobs_| holds the strong references so shutdown
  // can answer a job the worker has already dropped.
  std::mutex mutex_;
  std::condition_variable wake_;
  std::deque<std::shared_ptr<Job>> jobs_;
  size_t queued_bytes_ = 0;
  // The job the worker is decoding right now, so shutdown can answer it too.
  std::shared_ptr<Job> active_;
  std::shared_ptr<Job> ready_;
  std::thread worker_;
  bool stopping_ = false;
  bool shut_down_ = false;
};

}  // namespace heic_image

#endif  // RUNNER_HEIC_IMAGE_CHANNEL_H_
