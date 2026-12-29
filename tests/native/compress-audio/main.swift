import AVFoundation

func expect(_ condition: Bool, _ message: String) {
  if !condition { fatalError(message) }
}

let directory = FileManager.default.temporaryDirectory.appendingPathComponent("compress-audio-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
let sourceWidth = 640, outputWidth = 320

func wait(_ label: String, _ start: (@escaping () -> Void) -> Void) {
  let done = DispatchSemaphore(value: 0)
  start { done.signal() }
  expect(done.wait(timeout: .now() + 60) == .success, "\(label): timed out")
}

/// Writes a 2 s 30 fps .mov with a tone encoded as `audioFormat`.
func writeClip(_ name: String, audioFormat: AudioFormatID, sampleRate: Double) throws -> URL {
  let url = directory.appendingPathComponent(name)
  let height = 360, seconds = 2
  let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
  let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: sourceWidth, AVVideoHeightKey: height,
    AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000],
  ])
  let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: sourceWidth, kCVPixelBufferHeightKey as String: height,
  ])
  let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
    AVFormatIDKey: audioFormat, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
  ])
  writer.add(video)
  writer.add(audio)
  expect(writer.startWriting(), "\(name): \(String(describing: writer.error))")
  writer.startSession(atSourceTime: .zero)

  let group = DispatchGroup()
  group.enter()
  var frame = 0
  video.requestMediaDataWhenReady(on: DispatchQueue(label: "video")) {
    while video.isReadyForMoreMediaData {
      guard frame < seconds * 30 else {
        video.markAsFinished()
        group.leave()
        return
      }
      var buffer: CVPixelBuffer!
      CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
      CVPixelBufferLockBaseAddress(buffer, [])
      // Noise keeps the source larger than the output, so it isn't copied over it.
      arc4random_buf(CVPixelBufferGetBaseAddress(buffer)!, CVPixelBufferGetBytesPerRow(buffer) * height)
      CVPixelBufferUnlockBaseAddress(buffer, [])
      expect(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)),
             "\(name): cannot append video")
      frame += 1
    }
  }

  group.enter()
  let pcm = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true)!
  let chunk = 1024, total = Int(sampleRate) * seconds
  var position = 0
  audio.requestMediaDataWhenReady(on: DispatchQueue(label: "audio")) {
    while audio.isReadyForMoreMediaData {
      let count = min(chunk, total - position)
      guard count > 0 else {
        audio.markAsFinished()
        group.leave()
        return
      }
      let samples = (0..<count).map { i in
        Int16(8000 * sin(2 * Double.pi * 440 * Double(position + i) / sampleRate))
      }
      var block: CMBlockBuffer!
      CMBlockBufferCreateWithMemoryBlock(
        allocator: nil, memoryBlock: nil, blockLength: count * 2, blockAllocator: nil, customBlockSource: nil,
        offsetToData: 0, dataLength: count * 2, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
      CMBlockBufferReplaceDataBytes(with: samples, blockBuffer: block, offsetIntoDestination: 0, dataLength: count * 2)
      var sample: CMSampleBuffer!
      CMAudioSampleBufferCreateReadyWithPacketDescriptions(
        allocator: nil, dataBuffer: block, formatDescription: pcm.formatDescription, sampleCount: count,
        presentationTimeStamp: CMTime(value: CMTimeValue(position), timescale: CMTimeScale(sampleRate)),
        packetDescriptions: nil, sampleBufferOut: &sample)
      expect(audio.append(sample), "\(name): cannot append audio")
      position += count
    }
  }
  wait(name) { done in
    group.notify(queue: .global()) { writer.finishWriting(completionHandler: done) }
  }
  expect(writer.status == .completed, "\(name): \(String(describing: writer.error))")
  return url
}

func compress(_ source: URL, _ name: String, start: Double? = nil, end: Double? = nil, mute: Bool = false)
  -> (output: AVURLAsset, error: Error?) {
  let output = directory.appendingPathComponent(name)
  var failure: Error?
  wait(name) { done in
    VideoProcessor.compressVideo(
      uri: source.path, startMs: start, endMs: end, quality: "medium", bitrate: 500_000, targetSizeInMB: 0,
      minResolution: 0, maxWidth: Double(outputWidth), muteAudio: mute, outputPath: output.path,
      onProgress: { _ in }, completion: { _, error in
        failure = error
        done()
      })
  }
  return (AVURLAsset(url: output), failure)
}

func compressed(_ source: URL, _ name: String, start: Double? = nil, end: Double? = nil, mute: Bool = false) -> AVURLAsset {
  let (output, error) = compress(source, name, start: start, end: end, mute: mute)
  expect(error == nil, "\(name): \(String(describing: error))")
  // The source is copied over an output that grew, which would bring its audio back.
  let width = output.tracks(withMediaType: .video).first?.naturalSize.width
  expect(width == CGFloat(outputWidth), "\(name): not re-encoded")
  return output
}

/// The audio as stored, without decoding.
func audioBytes(_ asset: AVAsset) throws -> Data {
  let reader = try AVAssetReader(asset: asset)
  let output = AVAssetReaderTrackOutput(track: asset.tracks(withMediaType: .audio)[0], outputSettings: nil)
  reader.add(output)
  reader.startReading()
  var data = Data()
  while let sample = output.copyNextSampleBuffer() {
    if let block = CMSampleBufferGetDataBuffer(sample) { data.append(try block.dataBytes()) }
  }
  expect(reader.status == .completed, "cannot read audio")
  return data
}

let aac = try writeClip("aac.mov", audioFormat: kAudioFormatMPEG4AAC, sampleRate: 44_100)

let full = compressed(aac, "full.mp4")
expect(full.tracks(withMediaType: .audio).count == 1, "full.mp4: audio track is missing")
let sourceAudio = try audioBytes(AVURLAsset(url: aac))
let fullAudio = try audioBytes(full)
expect(!sourceAudio.isEmpty && fullAudio == sourceAudio, "full.mp4: audio differs from the source")

let trimmed = compressed(aac, "trimmed.mp4", start: 500, end: 1_500)
let trimmedAudio = trimmed.tracks(withMediaType: .audio).first
expect(trimmedAudio != nil, "trimmed.mp4: audio track is missing")
expect(abs(trimmedAudio!.timeRange.duration.seconds - 1) < 0.05,
       "trimmed.mp4: audio lasts \(trimmedAudio!.timeRange.duration.seconds) s")

expect(compressed(aac, "muted.mp4", mute: true).tracks(withMediaType: .audio).isEmpty, "muted.mp4: has audio")

let ulaw = try writeClip("ulaw.mov", audioFormat: kAudioFormatULaw, sampleRate: 8_000)
expect(compress(ulaw, "ulaw.mp4").error != nil, "ulaw.mp4: audio was dropped without an error")
expect(compressed(ulaw, "ulaw-muted.mp4", mute: true).tracks(withMediaType: .audio).isEmpty, "ulaw-muted.mp4: has audio")

try? FileManager.default.removeItem(at: directory)
print("Compression audio tests passed")
